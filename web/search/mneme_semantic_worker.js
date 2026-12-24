// Dedicated Web Worker for off-thread offline semantic search (MNE1/MNB1 + MNV1).
// Reads cached binary modules directly from Cache Storage (matching
// web/mneme_web_storage.js), runs BERT linear layers via a compact self-contained
// WebAssembly SIMD128 kernel (with a tiled Float32Array JS fallback), and
// executes two-stage MNV1 Hamming -> int8 dot-product search off the UI thread.
(function (global) {
  'use strict';

  var CACHE_PREFIX = 'mneme-resources-v1-';
  var MNE1_HEADER_BYTES = 24;
  var MNB1_HEADER_BYTES = 64;
  var MNV1_HEADER_BYTES = 32;
  var MNE1_FLAG_LOWERCASE = 1;
  var MNE1_FLAG_STRIP_ACCENTS = 2;
  var MNB1_FLAG_LOWERCASE = 1;
  var MNB1_FLAG_STRIP_ACCENTS = 2;
  var MNB1_FLAG_CLS_POOLING = 4;
  var MNV1_FLAG_HAS_INT8 = 1;
  var LN_EPS = 1e-12;
  var INV_SQRT2 = 0.7071067811865475;
  var UNICODE_PUNCT = /^\p{P}$/u;

  var IS_LITTLE_ENDIAN = (function () {
    var buf = new ArrayBuffer(4);
    new Uint32Array(buf)[0] = 0x01020304;
    return new Uint8Array(buf)[0] === 0x04;
  })();

  var textDecoder =
    typeof TextDecoder === 'function' ? new TextDecoder('utf-8') : null;

  function decodeUtf8(bytes, start, end) {
    var view = bytes.subarray(start, end);
    if (textDecoder) {
      return textDecoder.decode(view);
    }
    var out = '';
    for (var i = 0; i < view.length; i++) {
      out += String.fromCharCode(view[i]);
    }
    return out;
  }

  function align4(v) {
    return (v + 3) & ~3;
  }

  function align16(v) {
    return (v + 15) & ~15;
  }

  function cacheRequestUrl(namespace, id) {
    return (
      'https://mneme.local/' +
      encodeURIComponent(namespace) +
      '/' +
      encodeURIComponent(id)
    );
  }

  async function readCachedGunzipped(namespace, id) {
    if (!global.caches || typeof global.caches.open !== 'function') {
      return null;
    }
    var cache = await global.caches.open(CACHE_PREFIX + namespace);
    var match = await cache.match(cacheRequestUrl(namespace, id));
    if (!match) return null;

    if (
      id.endsWith('.gz') &&
      typeof global.DecompressionStream === 'function' &&
      match.body
    ) {
      var stream = match.body.pipeThrough(
        new global.DecompressionStream('gzip')
      );
      var buf = await new Response(stream).arrayBuffer();
      return new Uint8Array(buf);
    }
    var raw = await match.arrayBuffer();
    return new Uint8Array(raw);
  }

  // ---------------------------------------------------------------------------
  // WordPiece tokenizer matching lib/search/wordpiece_tokenizer.dart
  // ---------------------------------------------------------------------------

  function isCombiningMark(r) {
    return (
      (r >= 0x0300 && r <= 0x036f) ||
      (r >= 0x1ab0 && r <= 0x1aff) ||
      (r >= 0x1dc0 && r <= 0x1dff) ||
      (r >= 0x20d0 && r <= 0x20ff) ||
      (r >= 0xfe20 && r <= 0xfe2f)
    );
  }

  function isControl(r) {
    if (r === 0x09 || r === 0x0a || r === 0x0d) return false;
    return r <= 0x1f || (r >= 0x7f && r <= 0x9f) || r === 0xfffd || r === 0x00;
  }

  function isWhitespace(r) {
    return (
      r === 0x20 ||
      r === 0x09 ||
      r === 0x0a ||
      r === 0x0d ||
      r === 0xa0 ||
      r === 0x1680 ||
      (r >= 0x2000 && r <= 0x200a) ||
      r === 0x2028 ||
      r === 0x2029 ||
      r === 0x202f ||
      r === 0x205f ||
      r === 0x3000
    );
  }

  function isPunctuation(r, ch) {
    if (
      (r >= 33 && r <= 47) ||
      (r >= 58 && r <= 64) ||
      (r >= 91 && r <= 96) ||
      (r >= 123 && r <= 126)
    ) {
      return true;
    }
    if (r < 128) return false;
    return UNICODE_PUNCT.test(ch);
  }

  function isCjk(r) {
    return (
      (r >= 0x4e00 && r <= 0x9fff) ||
      (r >= 0x3400 && r <= 0x4dbf) ||
      (r >= 0x20000 && r <= 0x2a6df) ||
      (r >= 0x2a700 && r <= 0x2b73f) ||
      (r >= 0x2b740 && r <= 0x2b81f) ||
      (r >= 0x2b820 && r <= 0x2ceaf) ||
      (r >= 0xf900 && r <= 0xfaff) ||
      (r >= 0x2f800 && r <= 0x2fa1f)
    );
  }

  class WordPieceTokenizer {
    constructor(vocab, options) {
      options = options || {};
      this.vocab = vocab;
      this.lowercase = options.lowercase !== undefined ? Boolean(options.lowercase) : true;
      this.stripAccents = Boolean(options.stripAccents);
      this.maxInputCharsPerWord =
        options.maxInputCharsPerWord !== undefined
          ? options.maxInputCharsPerWord
          : 100;
      this.unkTokenId =
        options.unkTokenId !== undefined ? options.unkTokenId : null;
    }

    tokenize(text) {
      if (!text) return [];
      var normalized = this._normalize(text);
      var preTokens = this._preTokenize(normalized);
      var ids = [];
      for (var i = 0; i < preTokens.length; i++) {
        this._encodeWord(preTokens[i], ids);
      }
      return ids;
    }

    _normalize(text) {
      var result = this.lowercase ? text.toLowerCase() : text;
      if (this.stripAccents) {
        var decomposed = result.normalize('NFD');
        var out = '';
        for (var ch of decomposed) {
          if (!isCombiningMark(ch.codePointAt(0))) {
            out += ch;
          }
        }
        result = out;
      }
      return result;
    }

    _preTokenize(text) {
      var tokens = [];
      var current = '';
      for (var ch of text) {
        var r = ch.codePointAt(0);
        if (isWhitespace(r) || isControl(r)) {
          if (current.length > 0) {
            tokens.push(current);
            current = '';
          }
        } else if (isPunctuation(r, ch) || isCjk(r)) {
          if (current.length > 0) {
            tokens.push(current);
            current = '';
          }
          tokens.push(ch);
        } else {
          current += ch;
        }
      }
      if (current.length > 0) {
        tokens.push(current);
      }
      return tokens;
    }

    _encodeWord(word, out) {
      if (!word) return;
      if (word.length > this.maxInputCharsPerWord) {
        if (this.unkTokenId !== null) out.push(this.unkTokenId);
        return;
      }
      var direct = this.vocab.get(word);
      if (direct !== undefined) {
        out.push(direct);
        return;
      }

      var chars = Array.from(word);
      var subIds = [];
      var start = 0;
      while (start < chars.length) {
        var end = chars.length;
        var found = undefined;
        while (start < end) {
          var slice = chars.slice(start, end).join('');
          var candidate = start === 0 ? slice : '##' + slice;
          var id = this.vocab.get(candidate);
          if (id !== undefined) {
            found = id;
            break;
          }
          end--;
        }
        if (found === undefined) {
          if (this.unkTokenId !== null) out.push(this.unkTokenId);
          return;
        }
        subIds.push(found);
        start = end;
      }
      for (var i = 0; i < subIds.length; i++) {
        out.push(subIds[i]);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Compact WebAssembly SIMD128 4-token-tiled f32 matmul kernel (~680 bytes)
  // Signature: linear(xPtr, wPtr, biasPtr, outPtr, seqLen, outDim, inDim)
  // Precondition: inDim is a positive multiple of 4; arena pointers 16B aligned.
  // ---------------------------------------------------------------------------

  function uleb(v) {
    var out = [];
    do {
      var b = v & 0x7f;
      v >>>= 7;
      if (v) b |= 0x80;
      out.push(b);
    } while (v);
    return out;
  }

  function wasmSection(id, bytes) {
    return [id].concat(uleb(bytes.length), bytes);
  }

  function wasmStr(s) {
    var bytes = [];
    for (var i = 0; i < s.length; i++) {
      bytes.push(s.charCodeAt(i));
    }
    return uleb(bytes.length).concat(bytes);
  }

  function buildLinearWasmSimd() {
    var I32 = 0x7f;
    var F32 = 0x7d;
    var V128 = 0x7b;
    var V128_LOAD = [0xfd, 0x00, 0x02, 0x00];
    var F32X4_SPLAT = [0xfd, 0x13];
    var F32X4_ADD = [0xfd].concat(uleb(0xe4));
    var F32X4_MUL = [0xfd].concat(uleb(0xe6));
    function f32x4Extract(lane) {
      return [0xfd, 0x1f, lane];
    }

    function storeAcc(outLocal, accLocal, oLocal, bvLocal) {
      return [
        0x20, outLocal, 0x20, oLocal, 0x41, 2, 0x74, 0x6a,
        0x20, accLocal
      ].concat(
        f32x4Extract(0),
        [0x20, accLocal], f32x4Extract(1), [0x92],
        [0x20, accLocal], f32x4Extract(2), [0x92],
        [0x20, accLocal], f32x4Extract(3), [0x92],
        [0x20, bvLocal, 0x92, 0x38, 0x02, 0x00]
      );
    }

    // Params: 0:xPtr, 1:wPtr, 2:biasPtr, 3:outPtr, 4:seqLen, 5:outDim, 6:inDim
    // i32 locals: 7:t, 8:o, 9:iOff, 10:wp, 11:inBytes, 12:outBytes,
    //   13:x0, 14:x1, 15:x2, 16:x3, 17:o0, 18:o1, 19:o2, 20:o3
    // v128 locals: 21:a0, 22:a1, 23:a2, 24:a3, 25:wv
    // f32 local: 26:bv
    var body = [
      3,
      14, I32,
      5, V128,
      1, F32,

      // inBytes = inDim << 2; outBytes = outDim << 2; t = 0
      0x20, 6, 0x41, 2, 0x74, 0x21, 11,
      0x20, 5, 0x41, 2, 0x74, 0x21, 12,
      0x41, 0, 0x21, 7,

      // 4-token loop: while (t + 4 <= seqLen)
      0x02, 0x40,
      0x03, 0x40,
        0x20, 7, 0x41, 4, 0x6a, 0x20, 4, 0x4a, 0x0d, 1,
        0x20, 0, 0x20, 7, 0x20, 11, 0x6c, 0x6a, 0x22, 13,
        0x20, 11, 0x6a, 0x22, 14,
        0x20, 11, 0x6a, 0x22, 15,
        0x20, 11, 0x6a, 0x21, 16,
        0x20, 3, 0x20, 7, 0x20, 12, 0x6c, 0x6a, 0x22, 17,
        0x20, 12, 0x6a, 0x22, 18,
        0x20, 12, 0x6a, 0x22, 19,
        0x20, 12, 0x6a, 0x21, 20,

        0x20, 1, 0x21, 10,
        0x41, 0, 0x21, 8,
        0x02, 0x40,
        0x03, 0x40,
          0x20, 8, 0x20, 5, 0x4e, 0x0d, 1,
          0x43, 0, 0, 0, 0
    ].concat(
      F32X4_SPLAT, [0x22, 21, 0x22, 22, 0x22, 23, 0x21, 24],
      [0x41, 0, 0x21, 9, 0x02, 0x40, 0x03, 0x40, 0x20, 9, 0x20, 11, 0x4f, 0x0d, 1],
      [0x20, 10], V128_LOAD, [0x21, 25],
      [0x20, 21, 0x20, 13, 0x20, 9, 0x6a], V128_LOAD, [0x20, 25], F32X4_MUL, F32X4_ADD, [0x21, 21],
      [0x20, 22, 0x20, 14, 0x20, 9, 0x6a], V128_LOAD, [0x20, 25], F32X4_MUL, F32X4_ADD, [0x21, 22],
      [0x20, 23, 0x20, 15, 0x20, 9, 0x6a], V128_LOAD, [0x20, 25], F32X4_MUL, F32X4_ADD, [0x21, 23],
      [0x20, 24, 0x20, 16, 0x20, 9, 0x6a], V128_LOAD, [0x20, 25], F32X4_MUL, F32X4_ADD, [0x21, 24],
      [
        0x20, 10, 0x41, 16, 0x6a, 0x21, 10,
        0x20, 9, 0x41, 16, 0x6a, 0x21, 9,
        0x0c, 0, 0x0b, 0x0b,
        0x20, 2, 0x20, 8, 0x41, 2, 0x74, 0x6a, 0x2a, 0x02, 0x00, 0x21, 26
      ],
      storeAcc(17, 21, 8, 26),
      storeAcc(18, 22, 8, 26),
      storeAcc(19, 23, 8, 26),
      storeAcc(20, 24, 8, 26),
      [
        0x20, 8, 0x41, 1, 0x6a, 0x21, 8,
        0x0c, 0, 0x0b, 0x0b,
        0x20, 7, 0x41, 4, 0x6a, 0x21, 7,
        0x0c, 0, 0x0b, 0x0b,

        // Remainder loop: 0..3 tokens
        0x02, 0x40,
        0x03, 0x40,
          0x20, 7, 0x20, 4, 0x4e, 0x0d, 1,
          0x20, 0, 0x20, 7, 0x20, 11, 0x6c, 0x6a, 0x21, 13,
          0x20, 3, 0x20, 7, 0x20, 12, 0x6c, 0x6a, 0x21, 17,
          0x20, 1, 0x21, 10,
          0x41, 0, 0x21, 8,
          0x02, 0x40,
          0x03, 0x40,
            0x20, 8, 0x20, 5, 0x4e, 0x0d, 1,
            0x43, 0, 0, 0, 0
      ],
      F32X4_SPLAT, [0x21, 21],
      [0x41, 0, 0x21, 9, 0x02, 0x40, 0x03, 0x40, 0x20, 9, 0x20, 11, 0x4f, 0x0d, 1],
      [0x20, 21, 0x20, 13, 0x20, 9, 0x6a], V128_LOAD, [0x20, 10], V128_LOAD, F32X4_MUL, F32X4_ADD, [0x21, 21],
      [
        0x20, 10, 0x41, 16, 0x6a, 0x21, 10,
        0x20, 9, 0x41, 16, 0x6a, 0x21, 9,
        0x0c, 0, 0x0b, 0x0b,
        0x20, 2, 0x20, 8, 0x41, 2, 0x74, 0x6a, 0x2a, 0x02, 0x00, 0x21, 26
      ],
      storeAcc(17, 21, 8, 26),
      [
        0x20, 8, 0x41, 1, 0x6a, 0x21, 8,
        0x0c, 0, 0x0b, 0x0b,
        0x20, 7, 0x41, 1, 0x6a, 0x21, 7,
        0x0c, 0, 0x0b, 0x0b,
        0x0b
      ]
    );

    return new Uint8Array(
      [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00].concat(
        wasmSection(1, [1, 0x60, 7, I32, I32, I32, I32, I32, I32, I32, 0]),
        wasmSection(2, [1].concat(wasmStr('env'), wasmStr('mem'), [0x02, 0x00, 1])),
        wasmSection(3, [1, 0]),
        wasmSection(7, [1].concat(wasmStr('linear'), [0x00, 0])),
        wasmSection(10, [1].concat(uleb(body.length), body))
      )
    );
  }

  var cachedWasmModule = undefined;
  function getLinearWasmModule() {
    if (cachedWasmModule !== undefined) return cachedWasmModule;
    try {
      if (
        typeof global.WebAssembly !== 'object' ||
        typeof global.WebAssembly.validate !== 'function'
      ) {
        cachedWasmModule = null;
        return null;
      }
      var bytes = buildLinearWasmSimd();
      if (!global.WebAssembly.validate(bytes)) {
        cachedWasmModule = null;
        return null;
      }
      cachedWasmModule = new global.WebAssembly.Module(bytes);
    } catch (_) {
      cachedWasmModule = null;
    }
    return cachedWasmModule;
  }

  function linearScalarJs(inp, seqLen, w, bias, outDim, inDim, out) {
    var t = 0;
    for (; t + 3 < seqLen; t += 4) {
      var x0 = t * inDim;
      var x1 = x0 + inDim;
      var x2 = x1 + inDim;
      var x3 = x2 + inDim;
      var o0 = t * outDim;
      var o1 = o0 + outDim;
      var o2 = o1 + outDim;
      var o3 = o2 + outDim;
      for (var o = 0; o < outDim; o++) {
        var wBase = o * inDim;
        var b = bias[o];
        var s0 = b;
        var s1 = b;
        var s2 = b;
        var s3 = b;
        for (var i = 0; i < inDim; i++) {
          var wv = w[wBase + i];
          s0 += inp[x0 + i] * wv;
          s1 += inp[x1 + i] * wv;
          s2 += inp[x2 + i] * wv;
          s3 += inp[x3 + i] * wv;
        }
        out[o0 + o] = s0;
        out[o1 + o] = s1;
        out[o2 + o] = s2;
        out[o3 + o] = s3;
      }
    }
    for (; t < seqLen; t++) {
      var xBase = t * inDim;
      var oBase = t * outDim;
      for (var o2i = 0; o2i < outDim; o2i++) {
        var wb = o2i * inDim;
        var s = bias[o2i];
        for (var k = 0; k < inDim; k++) {
          s += inp[xBase + k] * w[wb + k];
        }
        out[oBase + o2i] = s;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // MNE1 static embedder matching lib/search/static_embedder.dart
  // ---------------------------------------------------------------------------

  function parseMne1(bytes) {
    if (bytes.byteLength < MNE1_HEADER_BYTES) {
      throw new Error('MNE1 payload too short: ' + bytes.byteLength + ' bytes');
    }
    if (
      bytes[0] !== 0x4d ||
      bytes[1] !== 0x4e ||
      bytes[2] !== 0x45 ||
      bytes[3] !== 0x31
    ) {
      throw new Error('Invalid MNE1 magic header');
    }
    var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    var version = view.getUint32(4, true);
    if (version !== 1) {
      throw new Error('Unsupported MNE1 version: ' + version);
    }
    var vocabSize = view.getUint32(8, true);
    var dims = view.getUint32(12, true);
    var flags = view.getUint32(16, true);
    var vocabSectionBytes = view.getUint32(20, true);
    if (dims === 0) {
      throw new Error('MNE1 dims must be positive');
    }
    var lowercase = (flags & MNE1_FLAG_LOWERCASE) !== 0;
    var stripAccents = (flags & MNE1_FLAG_STRIP_ACCENTS) !== 0;
    var vocabEnd = MNE1_HEADER_BYTES + vocabSectionBytes;
    if (vocabEnd > bytes.byteLength) {
      throw new Error('MNE1 vocab section exceeds payload length');
    }

    var vocab = new Map();
    var offset = MNE1_HEADER_BYTES;
    for (var i = 0; i < vocabSize; i++) {
      if (offset + 2 > vocabEnd) {
        throw new Error('MNE1 truncated vocab entry at index ' + i);
      }
      var len = view.getUint16(offset, true);
      offset += 2;
      if (offset + len > vocabEnd) {
        throw new Error('MNE1 truncated vocab token at index ' + i);
      }
      var token = decodeUtf8(bytes, offset, offset + len);
      offset += len;
      if (!vocab.has(token)) vocab.set(token, i);
    }

    var scalesOffset = align4(vocabEnd);
    var weightsOffset = scalesOffset + vocabSize * 4;
    var weightsLen = vocabSize * dims;
    var expectedEnd = weightsOffset + weightsLen;
    if (expectedEnd > bytes.byteLength) {
      throw new Error('MNE1 payload truncated');
    }

    var scales = new Float32Array(vocabSize);
    for (var s = 0; s < vocabSize; s++) {
      scales[s] = view.getFloat32(scalesOffset + s * 4, true);
    }
    var weights = new Int8Array(weightsLen);
    weights.set(new Int8Array(bytes.buffer, bytes.byteOffset + weightsOffset, weightsLen));

    var tokenizer = new WordPieceTokenizer(vocab, {
      lowercase: lowercase,
      stripAccents: stripAccents,
    });

    return {
      kind: 'MNE1',
      dims: dims,
      embed: function (text) {
        var ids = tokenizer.tokenize(text);
        if (ids.length === 0) return null;
        var vec = new Float32Array(dims);
        var used = 0;
        for (var j = 0; j < ids.length; j++) {
          var id = ids[j];
          if (id < 0 || id >= vocabSize) continue;
          var scale = scales[id];
          var base = id * dims;
          for (var d = 0; d < dims; d++) {
            vec[d] += weights[base + d] * scale;
          }
          used++;
        }
        if (used === 0) return null;
        var sumSq = 0;
        var invUsed = 1.0 / used;
        for (var d2 = 0; d2 < dims; d2++) {
          var val = vec[d2] * invUsed;
          vec[d2] = val;
          sumSq += val * val;
        }
        if (sumSq <= 0 || !Number.isFinite(sumSq)) return null;
        var invNorm = 1.0 / Math.sqrt(sumSq);
        for (var d3 = 0; d3 < dims; d3++) {
          vec[d3] *= invNorm;
        }
        return vec;
      },
    };
  }

  // ---------------------------------------------------------------------------
  // MNB1 BERT embedder matching lib/search/bert_embedder.dart
  // ---------------------------------------------------------------------------

  function erf(x) {
    var sign = x < 0 ? -1.0 : 1.0;
    var ax = Math.abs(x);
    var t = 1.0 / (1.0 + 0.3275911 * ax);
    var poly =
      (((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) *
        t +
        0.254829592));
    return sign * (1.0 - poly * t * Math.exp(-ax * ax));
  }

  function gelu(x) {
    return 0.5 * x * (1.0 + erf(x * INV_SQRT2));
  }

  function layerNormInPlace(x, seqLen, dim, weight, bias) {
    var invDim = 1.0 / dim;
    for (var t = 0; t < seqLen; t++) {
      var base = t * dim;
      var mean = 0;
      for (var d = 0; d < dim; d++) mean += x[base + d];
      mean *= invDim;

      var variance = 0;
      for (var d2 = 0; d2 < dim; d2++) {
        var diff = x[base + d2] - mean;
        variance += diff * diff;
      }
      var invStd = 1.0 / Math.sqrt(variance * invDim + LN_EPS);
      for (var d3 = 0; d3 < dim; d3++) {
        x[base + d3] = (x[base + d3] - mean) * invStd * weight[d3] + bias[d3];
      }
    }
  }

  function selfAttention(q, k, v, seqLen, h, numHeads, headDim, attnScale, out, scores) {
    for (var head = 0; head < numHeads; head++) {
      var headOff = head * headDim;
      for (var t = 0; t < seqLen; t++) {
        var qBase = t * h + headOff;
        var maxScore = -Infinity;
        for (var s = 0; s < seqLen; s++) {
          var kBase = s * h + headOff;
          var dot = 0;
          for (var d = 0; d < headDim; d++) {
            dot += q[qBase + d] * k[kBase + d];
          }
          var scaled = dot * attnScale;
          scores[s] = scaled;
          if (scaled > maxScore) maxScore = scaled;
        }
        var sumExp = 0;
        for (var s2 = 0; s2 < seqLen; s2++) {
          var e = Math.exp(scores[s2] - maxScore);
          scores[s2] = e;
          sumExp += e;
        }
        var invSum = 1.0 / sumExp;
        var oBase = t * h + headOff;
        for (var d2 = 0; d2 < headDim; d2++) {
          var acc = 0;
          for (var s3 = 0; s3 < seqLen; s3++) {
            acc += scores[s3] * v[s3 * h + headOff + d2];
          }
          out[oBase + d2] = acc * invSum;
        }
      }
    }
  }

  function parseMnb1(bytes, options) {
    options = options || {};
    if (bytes.byteLength < MNB1_HEADER_BYTES) {
      throw new Error('MNB1 payload too short: ' + bytes.byteLength + ' bytes');
    }
    if (
      bytes[0] !== 0x4d ||
      bytes[1] !== 0x4e ||
      bytes[2] !== 0x42 ||
      bytes[3] !== 0x31
    ) {
      throw new Error('Invalid MNB1 magic header');
    }
    var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    var version = view.getUint32(4, true);
    if (version !== 1) {
      throw new Error('Unsupported MNB1 version: ' + version);
    }
    var vocabSize = view.getUint32(8, true);
    var hiddenSize = view.getUint32(12, true);
    var outputDims = view.getUint32(16, true);
    var intermediateSize = view.getUint32(20, true);
    var numLayers = view.getUint32(24, true);
    var numHeads = view.getUint32(28, true);
    var maxPositions = view.getUint32(32, true);
    var flags = view.getUint32(36, true);
    var clsTokenId = view.getUint32(40, true);
    var sepTokenId = view.getUint32(44, true);
    var unkTokenId = view.getUint32(48, true);
    var vocabSectionBytes = view.getUint32(52, true);
    var queryPrefixBytes = view.getUint32(56, true);

    if (
      vocabSize === 0 ||
      hiddenSize === 0 ||
      hiddenSize % 4 !== 0 ||
      outputDims < hiddenSize ||
      intermediateSize === 0 ||
      intermediateSize % 4 !== 0 ||
      numLayers === 0 ||
      numHeads === 0 ||
      hiddenSize % numHeads !== 0 ||
      maxPositions < 4 ||
      clsTokenId >= vocabSize ||
      sepTokenId >= vocabSize ||
      unkTokenId >= vocabSize
    ) {
      throw new Error('Invalid MNB1 model dimensions or token IDs');
    }

    var lowercase = (flags & MNB1_FLAG_LOWERCASE) !== 0;
    var stripAccents = (flags & MNB1_FLAG_STRIP_ACCENTS) !== 0;
    var clsPooling = (flags & MNB1_FLAG_CLS_POOLING) !== 0;

    var vocabEnd = MNB1_HEADER_BYTES + vocabSectionBytes;
    var prefixEnd = vocabEnd + queryPrefixBytes;
    if (prefixEnd > bytes.byteLength) {
      throw new Error('MNB1 header sections exceed payload length');
    }

    var vocab = new Map();
    var offset = MNB1_HEADER_BYTES;
    for (var i = 0; i < vocabSize; i++) {
      if (offset + 2 > vocabEnd) {
        throw new Error('MNB1 truncated vocab entry at index ' + i);
      }
      var len = view.getUint16(offset, true);
      offset += 2;
      if (offset + len > vocabEnd) {
        throw new Error('MNB1 truncated vocab token at index ' + i);
      }
      var token = decodeUtf8(bytes, offset, offset + len);
      offset += len;
      if (!vocab.has(token)) vocab.set(token, i);
    }

    var queryPrefix = decodeUtf8(bytes, vocabEnd, prefixEnd);
    var weightsStart = align4(prefixEnd);
    var perLinearHH = hiddenSize * 4 + hiddenSize * hiddenSize + hiddenSize * 4;
    var perLinearHF =
      intermediateSize * 4 +
      intermediateSize * hiddenSize +
      intermediateSize * 4;
    var perLinearFH =
      hiddenSize * 4 + hiddenSize * intermediateSize + hiddenSize * 4;
    var perLayerBytes =
      4 * perLinearHH + perLinearHF + perLinearFH + 4 * hiddenSize * 4;
    var expectedEnd =
      weightsStart +
      vocabSize * 4 +
      vocabSize * hiddenSize +
      maxPositions * hiddenSize * 4 +
      2 * hiddenSize * 4 +
      numLayers * perLayerBytes;
    if (expectedEnd > bytes.byteLength) {
      throw new Error('MNB1 payload truncated');
    }

    var cursor = weightsStart;
    function readF32(count) {
      var out = new Float32Array(count);
      for (var k = 0; k < count; k++) {
        out[k] = view.getFloat32(cursor + k * 4, true);
      }
      cursor += count * 4;
      return out;
    }

    var wordScales = readF32(vocabSize);
    var wordWeightsLen = vocabSize * hiddenSize;
    var wordWeights = new Int8Array(wordWeightsLen);
    wordWeights.set(
      new Int8Array(bytes.buffer, bytes.byteOffset + cursor, wordWeightsLen)
    );
    cursor += wordWeightsLen;

    var posEmbeddings = readF32(maxPositions * hiddenSize);
    var embLnWeight = readF32(hiddenSize);
    var embLnBias = readF32(hiddenSize);

    var wasmMod = options.disableWasmSimd ? null : getLinearWasmModule();
    var useWasm = wasmMod !== null;

    var arenaPtr = 0;
    function reserveF32(n) {
      var p = align16(arenaPtr);
      arenaPtr = p + n * 4;
      return p;
    }

    var xPtr = 0;
    var qPtr = 0;
    var kPtr = 0;
    var vPtr = 0;
    var attnOutPtr = 0;
    var projPtr = 0;
    var midPtr = 0;
    var wasmMem = null;
    var wasmLinear = null;
    var arenaF32 = null;

    if (useWasm) {
      xPtr = reserveF32(maxPositions * hiddenSize);
      qPtr = reserveF32(maxPositions * hiddenSize);
      kPtr = reserveF32(maxPositions * hiddenSize);
      vPtr = reserveF32(maxPositions * hiddenSize);
      attnOutPtr = reserveF32(maxPositions * hiddenSize);
      projPtr = reserveF32(maxPositions * hiddenSize);
      midPtr = reserveF32(maxPositions * intermediateSize);

      var perLayerF32 =
        4 * (hiddenSize * hiddenSize + hiddenSize) +
        (intermediateSize * hiddenSize + intermediateSize) +
        (hiddenSize * intermediateSize + hiddenSize);
      // Account for 16-byte alignment padding between tensors (<= 16 bytes each, 12 tensors/layer).
      var totalArenaBytes = arenaPtr + numLayers * (perLayerF32 * 4 + 12 * 16) + 64;
      var pages = Math.max(1, Math.ceil(totalArenaBytes / 65536));
      wasmMem = new global.WebAssembly.Memory({ initial: pages });
      var inst = new global.WebAssembly.Instance(wasmMod, {
        env: { mem: wasmMem },
      });
      wasmLinear = inst.exports.linear;
      arenaF32 = new Float32Array(wasmMem.buffer);
    }

    function readLinear(outDim, inDim) {
      var scales = readF32(outDim);
      var count = outDim * inDim;
      var qBytes = new Int8Array(bytes.buffer, bytes.byteOffset + cursor, count);
      cursor += count;
      var bias = readF32(outDim);

      if (useWasm) {
        var wPtr = reserveF32(count);
        var wOff = wPtr >> 2;
        for (var o = 0; o < outDim; o++) {
          var s = scales[o];
          var base = o * inDim;
          for (var j = 0; j < inDim; j++) {
            arenaF32[wOff + base + j] = qBytes[base + j] * s;
          }
        }
        var bPtr = reserveF32(outDim);
        arenaF32.set(bias, bPtr >> 2);
        return { wPtr: wPtr, bPtr: bPtr, outDim: outDim, inDim: inDim };
      }

      var dequant = new Float32Array(count);
      for (var o2 = 0; o2 < outDim; o2++) {
        var s2 = scales[o2];
        var base2 = o2 * inDim;
        for (var j2 = 0; j2 < inDim; j2++) {
          dequant[base2 + j2] = qBytes[base2 + j2] * s2;
        }
      }
      return { weights: dequant, bias: bias, outDim: outDim, inDim: inDim };
    }

    var layers = [];
    for (var l = 0; l < numLayers; l++) {
      var q = readLinear(hiddenSize, hiddenSize);
      var k = readLinear(hiddenSize, hiddenSize);
      var v = readLinear(hiddenSize, hiddenSize);
      var o = readLinear(hiddenSize, hiddenSize);
      var attnLnWeight = readF32(hiddenSize);
      var attnLnBias = readF32(hiddenSize);
      var ffnUp = readLinear(intermediateSize, hiddenSize);
      var ffnDown = readLinear(hiddenSize, intermediateSize);
      var ffnLnWeight = readF32(hiddenSize);
      var ffnLnBias = readF32(hiddenSize);
      layers.push({
        q: q,
        k: k,
        v: v,
        o: o,
        attnLnWeight: attnLnWeight,
        attnLnBias: attnLnBias,
        ffnUp: ffnUp,
        ffnDown: ffnDown,
        ffnLnWeight: ffnLnWeight,
        ffnLnBias: ffnLnBias,
      });
    }

    var headDim = hiddenSize / numHeads;
    var attnScale = 1.0 / Math.sqrt(headDim);
    var tokenizer = new WordPieceTokenizer(vocab, {
      lowercase: lowercase,
      stripAccents: stripAccents,
      unkTokenId: unkTokenId,
    });

    var jsX = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsQ = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsK = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsV = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsAttn = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsProj = useWasm ? null : new Float32Array(maxPositions * hiddenSize);
    var jsMid = useWasm ? null : new Float32Array(maxPositions * intermediateSize);
    var scoresBuf = new Float32Array(maxPositions);

    return {
      kind: 'MNB1',
      dims: outputDims,
      wasmSimd: useWasm,
      embed: function (text) {
        var trimmed = String(text || '').trim();
        if (!trimmed) return null;

        var input = queryPrefix ? queryPrefix + trimmed : trimmed;
        var rawIds = tokenizer.tokenize(input);
        var maxBody = maxPositions - 2;
        var bodyLen = rawIds.length > maxBody ? maxBody : rawIds.length;
        var seqLen = bodyLen + 2;
        var xLen = seqLen * hiddenSize;
        var midLen = seqLen * intermediateSize;

        var x = useWasm
          ? arenaF32.subarray(xPtr >> 2, (xPtr >> 2) + xLen)
          : jsX.subarray(0, xLen);
        var q = useWasm
          ? arenaF32.subarray(qPtr >> 2, (qPtr >> 2) + xLen)
          : jsQ.subarray(0, xLen);
        var k = useWasm
          ? arenaF32.subarray(kPtr >> 2, (kPtr >> 2) + xLen)
          : jsK.subarray(0, xLen);
        var v = useWasm
          ? arenaF32.subarray(vPtr >> 2, (vPtr >> 2) + xLen)
          : jsV.subarray(0, xLen);
        var attnOut = useWasm
          ? arenaF32.subarray(attnOutPtr >> 2, (attnOutPtr >> 2) + xLen)
          : jsAttn.subarray(0, xLen);
        var proj = useWasm
          ? arenaF32.subarray(projPtr >> 2, (projPtr >> 2) + xLen)
          : jsProj.subarray(0, xLen);
        var mid = useWasm
          ? arenaF32.subarray(midPtr >> 2, (midPtr >> 2) + midLen)
          : jsMid.subarray(0, midLen);

        for (var t = 0; t < seqLen; t++) {
          var tokenId =
            t === 0
              ? clsTokenId
              : t === seqLen - 1
                ? sepTokenId
                : rawIds[t - 1];
          var scale = wordScales[tokenId];
          var wBase = tokenId * hiddenSize;
          var pBase = t * hiddenSize;
          for (var d = 0; d < hiddenSize; d++) {
            x[pBase + d] =
              wordWeights[wBase + d] * scale + posEmbeddings[pBase + d];
          }
        }
        layerNormInPlace(x, seqLen, hiddenSize, embLnWeight, embLnBias);

        for (var li = 0; li < layers.length; li++) {
          var layer = layers[li];
          if (useWasm) {
            wasmLinear(xPtr, layer.q.wPtr, layer.q.bPtr, qPtr, seqLen, hiddenSize, hiddenSize);
            wasmLinear(xPtr, layer.k.wPtr, layer.k.bPtr, kPtr, seqLen, hiddenSize, hiddenSize);
            wasmLinear(xPtr, layer.v.wPtr, layer.v.bPtr, vPtr, seqLen, hiddenSize, hiddenSize);
          } else {
            linearScalarJs(x, seqLen, layer.q.weights, layer.q.bias, hiddenSize, hiddenSize, q);
            linearScalarJs(x, seqLen, layer.k.weights, layer.k.bias, hiddenSize, hiddenSize, k);
            linearScalarJs(x, seqLen, layer.v.weights, layer.v.bias, hiddenSize, hiddenSize, v);
          }

          selfAttention(q, k, v, seqLen, hiddenSize, numHeads, headDim, attnScale, attnOut, scoresBuf);

          if (useWasm) {
            wasmLinear(attnOutPtr, layer.o.wPtr, layer.o.bPtr, projPtr, seqLen, hiddenSize, hiddenSize);
          } else {
            linearScalarJs(attnOut, seqLen, layer.o.weights, layer.o.bias, hiddenSize, hiddenSize, proj);
          }
          for (var a = 0; a < xLen; a++) x[a] += proj[a];
          layerNormInPlace(x, seqLen, hiddenSize, layer.attnLnWeight, layer.attnLnBias);

          if (useWasm) {
            wasmLinear(xPtr, layer.ffnUp.wPtr, layer.ffnUp.bPtr, midPtr, seqLen, intermediateSize, hiddenSize);
          } else {
            linearScalarJs(x, seqLen, layer.ffnUp.weights, layer.ffnUp.bias, intermediateSize, hiddenSize, mid);
          }
          for (var m = 0; m < midLen; m++) mid[m] = gelu(mid[m]);
          if (useWasm) {
            wasmLinear(midPtr, layer.ffnDown.wPtr, layer.ffnDown.bPtr, projPtr, seqLen, hiddenSize, intermediateSize);
          } else {
            linearScalarJs(mid, seqLen, layer.ffnDown.weights, layer.ffnDown.bias, hiddenSize, intermediateSize, proj);
          }
          for (var a2 = 0; a2 < xLen; a2++) x[a2] += proj[a2];
          layerNormInPlace(x, seqLen, hiddenSize, layer.ffnLnWeight, layer.ffnLnBias);
        }

        var pooled = new Float32Array(outputDims);
        if (clsPooling) {
          for (var d0 = 0; d0 < hiddenSize; d0++) pooled[d0] = x[d0];
        } else {
          var invSeq = 1.0 / seqLen;
          for (var tt = 0; tt < seqLen; tt++) {
            var base = tt * hiddenSize;
            for (var d1 = 0; d1 < hiddenSize; d1++) {
              pooled[d1] += x[base + d1];
            }
          }
          for (var d2 = 0; d2 < hiddenSize; d2++) pooled[d2] *= invSeq;
        }

        var sumSq = 0;
        for (var d3 = 0; d3 < hiddenSize; d3++) {
          var val = pooled[d3];
          sumSq += val * val;
        }
        if (sumSq <= 0 || !Number.isFinite(sumSq)) return null;
        var invNorm = 1.0 / Math.sqrt(sumSq);
        for (var d4 = 0; d4 < hiddenSize; d4++) pooled[d4] *= invNorm;
        return pooled;
      },
    };
  }

  function decodeEmbedderBytes(bytes, options) {
    if (!bytes || bytes.byteLength < 4) {
      throw new Error('Embedder payload too short');
    }
    var m0 = bytes[0];
    var m1 = bytes[1];
    var m2 = bytes[2];
    var m3 = bytes[3];
    if (m0 === 0x4d && m1 === 0x4e && m2 === 0x45 && m3 === 0x31) {
      return parseMne1(bytes);
    }
    if (m0 === 0x4d && m1 === 0x4e && m2 === 0x42 && m3 === 0x31) {
      return parseMnb1(bytes, options);
    }
    throw new Error('Unsupported embedder magic header');
  }

  // ---------------------------------------------------------------------------
  // MNV1 two-stage vector index matching lib/search/vector_index.dart
  // ---------------------------------------------------------------------------

  function popcount32(value) {
    var x = value >>> 0;
    x = (x - ((x >>> 1) & 0x55555555)) >>> 0;
    x = ((x & 0x33333333) + ((x >>> 2) & 0x33333333)) >>> 0;
    return (Math.imul((x + (x >>> 4)) & 0x0f0f0f0f, 0x01010101) >>> 24) & 0x3f;
  }

  function quantizeBinary(vec, outCode, wordsPerVec) {
    for (var w = 0; w < wordsPerVec; w++) {
      var word = 0;
      var base = w * 32;
      for (var b = 0; b < 32; b++) {
        if (vec[base + b] >= 0.0) {
          word |= 1 << b;
        }
      }
      outCode[w] = word >>> 0;
    }
  }

  function parseMnv1(bytes) {
    if (bytes.byteLength < MNV1_HEADER_BYTES) {
      throw new Error('MNV1 payload too short: ' + bytes.byteLength + ' bytes');
    }
    if (
      bytes[0] !== 0x4d ||
      bytes[1] !== 0x4e ||
      bytes[2] !== 0x56 ||
      bytes[3] !== 0x31
    ) {
      throw new Error('Invalid MNV1 magic header');
    }
    var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    var version = view.getUint32(4, true);
    if (version !== 1) {
      throw new Error('Unsupported MNV1 version: ' + version);
    }
    var count = view.getUint32(8, true);
    var dims = view.getUint32(12, true);
    var flags = view.getUint32(16, true);
    var uniquePoemCount = view.getUint32(20, true);
    var keysSectionBytes = view.getUint32(24, true);

    if (dims === 0 || dims % 32 !== 0) {
      throw new Error('MNV1 dims must be a positive multiple of 32: ' + dims);
    }
    var hasInt8Rescore = (flags & MNV1_FLAG_HAS_INT8) !== 0;
    var wordsPerVec = dims >>> 5;
    var keysEnd = MNV1_HEADER_BYTES + keysSectionBytes;
    if (keysEnd > bytes.byteLength) {
      throw new Error('MNV1 keys section exceeds payload length');
    }

    var uniqueKeys = new Array(uniquePoemCount);
    var offset = MNV1_HEADER_BYTES;
    for (var i = 0; i < uniquePoemCount; i++) {
      if (offset + 2 > keysEnd) {
        throw new Error('MNV1 truncated key entry at index ' + i);
      }
      var len = view.getUint16(offset, true);
      offset += 2;
      if (offset + len > keysEnd) {
        throw new Error('MNV1 truncated key bytes at index ' + i);
      }
      uniqueKeys[i] = decodeUtf8(bytes, offset, offset + len);
      offset += len;
    }

    var indicesOffset = align4(keysEnd);
    var codesOffset = indicesOffset + count * 4;
    var codesWordCount = count * wordsPerVec;
    var expectedEnd = codesOffset + codesWordCount * 4;
    var scalesOffset = expectedEnd;
    var int8Offset = scalesOffset + count * 4;
    if (hasInt8Rescore) {
      expectedEnd = int8Offset + count * dims;
    }
    if (expectedEnd > bytes.byteLength) {
      throw new Error('MNV1 payload truncated');
    }

    var aligned = IS_LITTLE_ENDIAN && (bytes.byteOffset + indicesOffset) % 4 === 0;
    var poemKeyIndices;
    var binaryCodes;
    var scales = null;
    var int8Vectors = null;

    if (aligned) {
      poemKeyIndices = new Uint32Array(
        bytes.buffer,
        bytes.byteOffset + indicesOffset,
        count
      );
      binaryCodes = new Uint32Array(
        bytes.buffer,
        bytes.byteOffset + codesOffset,
        codesWordCount
      );
      if (hasInt8Rescore) {
        scales = new Float32Array(
          bytes.buffer,
          bytes.byteOffset + scalesOffset,
          count
        );
      }
    } else {
      poemKeyIndices = new Uint32Array(count);
      for (var ii = 0; ii < count; ii++) {
        poemKeyIndices[ii] = view.getUint32(indicesOffset + ii * 4, true);
      }
      binaryCodes = new Uint32Array(codesWordCount);
      for (var ci = 0; ci < codesWordCount; ci++) {
        binaryCodes[ci] = view.getUint32(codesOffset + ci * 4, true);
      }
      if (hasInt8Rescore) {
        scales = new Float32Array(count);
        for (var si = 0; si < count; si++) {
          scales[si] = view.getFloat32(scalesOffset + si * 4, true);
        }
      }
    }

    for (var vi = 0; vi < count; vi++) {
      if (poemKeyIndices[vi] >= uniquePoemCount) {
        throw new Error('MNV1 key index out of bounds at ' + vi);
      }
    }

    if (hasInt8Rescore) {
      int8Vectors = new Int8Array(
        bytes.buffer,
        bytes.byteOffset + int8Offset,
        count * dims
      );
    }

    return {
      kind: 'MNV1',
      count: count,
      dims: dims,
      hasInt8Rescore: hasInt8Rescore,
      uniquePoemCount: uniquePoemCount,
      search: function (queryVector, options) {
        options = options || {};
        var limit = options.limit !== undefined ? options.limit : 20;
        var oversample = options.oversample !== undefined ? options.oversample : 200;
        var allowedPoemKeys = options.allowedPoemKeys || null;

        if (count === 0 || limit <= 0) return [];
        if (allowedPoemKeys && allowedPoemKeys.size === 0) return [];
        if (queryVector.length !== dims) return [];

        var allowedMask = null;
        if (allowedPoemKeys) {
          allowedMask = new Uint8Array(uniquePoemCount);
          var anyAllowed = false;
          for (var u = 0; u < uniquePoemCount; u++) {
            if (allowedPoemKeys.has(uniqueKeys[u])) {
              allowedMask[u] = 1;
              anyAllowed = true;
            }
          }
          if (!anyAllowed) return [];
        }

        var sumSq = 0;
        for (var d = 0; d < dims; d++) {
          var qv = queryVector[d];
          sumSq += qv * qv;
        }
        if (sumSq <= 0 || !Number.isFinite(sumSq)) return [];

        var normalizedQuery = new Float32Array(dims);
        var invNorm = 1.0 / Math.sqrt(sumSq);
        for (var d2 = 0; d2 < dims; d2++) {
          normalizedQuery[d2] = queryVector[d2] * invNorm;
        }

        var queryCode = new Uint32Array(wordsPerVec);
        quantizeBinary(normalizedQuery, queryCode, wordsPerVec);

        var candidateCap = Math.min(count, Math.max(oversample, limit));
        var topIdx = new Int32Array(candidateCap);
        var topDist = new Int32Array(candidateCap);
        var filled = 0;
        var worstPos = 0;
        var worstDist = -1;

        for (var i = 0; i < count; i++) {
          if (allowedMask && allowedMask[poemKeyIndices[i]] === 0) {
            continue;
          }
          var base = i * wordsPerVec;
          var dist = 0;
          for (var w = 0; w < wordsPerVec; w++) {
            dist += popcount32((queryCode[w] ^ binaryCodes[base + w]) >>> 0);
          }

          if (filled < candidateCap) {
            topIdx[filled] = i;
            topDist[filled] = dist;
            if (dist > worstDist) {
              worstDist = dist;
              worstPos = filled;
            }
            filled++;
          } else if (dist < worstDist) {
            topIdx[worstPos] = i;
            topDist[worstPos] = dist;
            worstDist = -1;
            for (var j = 0; j < candidateCap; j++) {
              if (topDist[j] > worstDist) {
                worstDist = topDist[j];
                worstPos = j;
              }
            }
          }
        }

        var bestByKey = new Map();
        var useRescore = hasInt8Rescore && scales !== null && int8Vectors !== null;
        for (var r = 0; r < filled; r++) {
          var rowIdx = topIdx[r];
          var key = uniqueKeys[poemKeyIndices[rowIdx]];
          var score;
          if (useRescore) {
            var scale = scales[rowIdx];
            var vecBase = rowIdx * dims;
            var dot = 0;
            for (var dd = 0; dd < dims; dd++) {
              dot += normalizedQuery[dd] * int8Vectors[vecBase + dd];
            }
            score = dot * scale;
          } else {
            score = 1.0 - (2.0 * topDist[r]) / dims;
          }
          var prev = bestByKey.get(key);
          if (prev === undefined || score > prev) {
            bestByKey.set(key, score);
          }
        }

        var hits = [];
        bestByKey.forEach(function (scoreVal, poemKey) {
          hits.push({ poemKey: poemKey, score: scoreVal });
        });
        hits.sort(function (a, b) {
          return b.score - a.score;
        });
        return hits.length > limit ? hits.slice(0, limit) : hits;
      },
    };
  }

  // ---------------------------------------------------------------------------
  // Worker cache & message loop
  // ---------------------------------------------------------------------------

  var modelPromises = new Map();
  var indexPromises = new Map();
  var latestSearchSeq = 0;

  function loadModel(modelId) {
    if (!modelId) return Promise.resolve(null);
    if (modelPromises.has(modelId)) return modelPromises.get(modelId);
    var p = readCachedGunzipped('models', modelId)
      .then(function (bytes) {
        if (!bytes) {
          modelPromises.delete(modelId);
          return null;
        }
        return decodeEmbedderBytes(bytes);
      })
      .catch(function () {
        modelPromises.delete(modelId);
        return null;
      });
    modelPromises.set(modelId, p);
    return p;
  }

  function loadIndex(lang) {
    if (!lang) return Promise.resolve(null);
    if (indexPromises.has(lang)) return indexPromises.get(lang);
    var id = lang + '.vec.bin.gz';
    var p = readCachedGunzipped('corpora', id)
      .then(function (bytes) {
        if (!bytes) {
          indexPromises.delete(lang);
          return null;
        }
        return parseMnv1(bytes);
      })
      .catch(function () {
        indexPromises.delete(lang);
        return null;
      });
    indexPromises.set(lang, p);
    return p;
  }

  function reply(payload) {
    if (typeof global.postMessage === 'function') {
      global.postMessage(payload);
    }
  }

  global.onmessage = async function (event) {
    var msg = event && event.data ? event.data : {};
    var id = msg.id;
    var type = msg.type;

    try {
      if (type === 'invalidate') {
        if (msg.language) {
          indexPromises.delete(msg.language);
        } else {
          modelPromises.clear();
          indexPromises.clear();
        }
        if (id !== undefined) reply({ id: id, ok: true });
        return;
      }

      if (type === 'warmUp') {
        var warmLangs = Array.isArray(msg.languages) ? msg.languages : [];
        var tasks = [loadModel(msg.modelId)];
        for (var wi = 0; wi < warmLangs.length; wi++) {
          tasks.push(loadIndex(warmLangs[wi]));
        }
        await Promise.all(tasks);
        if (id !== undefined) reply({ id: id, ok: true });
        return;
      }

      if (type === 'search') {
        var searchSeq = msg.searchSeq || 0;
        if (searchSeq > latestSearchSeq) {
          latestSearchSeq = searchSeq;
        }
        var trimmed = String(msg.query || '').trim();
        var limit = msg.limit || 0;
        var langs = Array.isArray(msg.languages) ? msg.languages : [];
        if (!trimmed || limit <= 0 || langs.length === 0) {
          reply({ id: id, ok: true, hits: [] });
          return;
        }
        var allowedList = msg.allowedPoemKeys;
        var allowedSet = null;
        if (Array.isArray(allowedList)) {
          if (allowedList.length === 0) {
            reply({ id: id, ok: true, hits: [] });
            return;
          }
          allowedSet = new Set(allowedList);
        }

        var loadTasks = [loadModel(msg.modelId)];
        for (var li = 0; li < langs.length; li++) {
          loadTasks.push(loadIndex(langs[li]));
        }
        var loaded = await Promise.all(loadTasks);
        if (searchSeq && searchSeq < latestSearchSeq) {
          reply({ id: id, ok: true, hits: [] });
          return;
        }

        var embedder = loaded[0];
        if (!embedder) {
          reply({ id: id, ok: true, hits: [] });
          return;
        }

        var queryVec = embedder.embed(trimmed);
        if (!queryVec) {
          reply({ id: id, ok: true, hits: [] });
          return;
        }

        var oversample = msg.oversample !== undefined ? msg.oversample : 200;
        var bestByKey = new Map();
        for (var idx = 1; idx < loaded.length; idx++) {
          var index = loaded[idx];
          if (!index || index.dims !== queryVec.length) continue;
          var hits = index.search(queryVec, {
            limit: limit,
            oversample: oversample,
            allowedPoemKeys: allowedSet,
          });
          for (var h = 0; h < hits.length; h++) {
            var hit = hits[h];
            var prev = bestByKey.get(hit.poemKey);
            if (prev === undefined || hit.score > prev) {
              bestByKey.set(hit.poemKey, hit.score);
            }
          }
        }

        var merged = [];
        bestByKey.forEach(function (score, poemKey) {
          merged.push({ poemKey: poemKey, score: score });
        });
        merged.sort(function (a, b) {
          return b.score - a.score;
        });
        if (merged.length > limit) {
          merged = merged.slice(0, limit);
        }
        reply({ id: id, ok: true, hits: merged });
        return;
      }

      if (id !== undefined) {
        reply({ id: id, ok: false, error: 'Unknown message type: ' + type });
      }
    } catch (err) {
      if (id !== undefined) {
        reply({
          id: id,
          ok: false,
          error: err && err.message ? err.message : String(err),
        });
      }
    }
  };

  global.__mnemeSemanticInternals = {
    WordPieceTokenizer: WordPieceTokenizer,
    parseMne1: parseMne1,
    parseMnb1: parseMnb1,
    parseMnv1: parseMnv1,
    decodeEmbedderBytes: decodeEmbedderBytes,
    buildLinearWasmSimd: buildLinearWasmSimd,
    popcount32: popcount32,
  };
})(typeof self !== 'undefined' ? self : globalThis);

// Browser file picker bridge for importing .txt and .md works into Mneme.
(function (global) {
  'use strict';

  const MAX_BYTES = 5 * 1024 * 1024;

  function isAvailable() {
    return typeof document !== 'undefined' && typeof document.createElement === 'function';
  }

  function pickTextFile() {
    return new Promise((resolve, reject) => {
      if (!isAvailable()) {
        resolve(null);
        return;
      }
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = '.txt,.md,text/plain,text/markdown';
      input.style.display = 'none';

      let settled = false;
      function cleanup() {
        if (input.parentNode) {
          input.parentNode.removeChild(input);
        }
      }

      input.addEventListener('change', async () => {
        if (settled) return;
        settled = true;
        try {
          const file = input.files && input.files[0];
          if (!file) {
            resolve(null);
            return;
          }
          if (file.size > MAX_BYTES) {
            reject(new Error('File is too large (max 5 MB).'));
            return;
          }
          const buffer = await file.arrayBuffer();
          resolve({
            name: file.name || 'imported.txt',
            bytes: new Uint8Array(buffer),
          });
        } catch (err) {
          reject(err);
        } finally {
          cleanup();
        }
      });

      input.addEventListener('cancel', () => {
        if (settled) return;
        settled = true;
        cleanup();
        resolve(null);
      });

      document.body.appendChild(input);
      input.click();
    });
  }

  global.MnemeFilePicker = {
    isAvailable,
    pickTextFile,
  };
})(typeof window !== 'undefined' ? window : globalThis);

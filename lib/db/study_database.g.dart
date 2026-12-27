// GENERATED CODE - DO NOT MODIFY BY HAND

// coverage:ignore-file
// ignore_for_file: type=lint

part of 'study_database.dart';

// ignore_for_file: type=lint
class $StudyCardsTable extends StudyCards
    with TableInfo<$StudyCardsTable, StudyCard> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StudyCardsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _poemKeyMeta = const VerificationMeta(
    'poemKey',
  );
  @override
  late final GeneratedColumn<String> poemKey = GeneratedColumn<String>(
    'poem_key',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 256,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _stateMeta = const VerificationMeta('state');
  @override
  late final GeneratedColumn<int> state = GeneratedColumn<int>(
    'state',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _stepMeta = const VerificationMeta('step');
  @override
  late final GeneratedColumn<int> step = GeneratedColumn<int>(
    'step',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _stabilityMeta = const VerificationMeta(
    'stability',
  );
  @override
  late final GeneratedColumn<double> stability = GeneratedColumn<double>(
    'stability',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _difficultyMeta = const VerificationMeta(
    'difficulty',
  );
  @override
  late final GeneratedColumn<double> difficulty = GeneratedColumn<double>(
    'difficulty',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _dueMillisMeta = const VerificationMeta(
    'dueMillis',
  );
  @override
  late final GeneratedColumn<int> dueMillis = GeneratedColumn<int>(
    'due_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastReviewMillisMeta = const VerificationMeta(
    'lastReviewMillis',
  );
  @override
  late final GeneratedColumn<int> lastReviewMillis = GeneratedColumn<int>(
    'last_review_millis',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    poemKey,
    state,
    step,
    stability,
    difficulty,
    dueMillis,
    lastReviewMillis,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'study_cards';
  @override
  VerificationContext validateIntegrity(
    Insertable<StudyCard> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('poem_key')) {
      context.handle(
        _poemKeyMeta,
        poemKey.isAcceptableOrUnknown(data['poem_key']!, _poemKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_poemKeyMeta);
    }
    if (data.containsKey('state')) {
      context.handle(
        _stateMeta,
        state.isAcceptableOrUnknown(data['state']!, _stateMeta),
      );
    } else if (isInserting) {
      context.missing(_stateMeta);
    }
    if (data.containsKey('step')) {
      context.handle(
        _stepMeta,
        step.isAcceptableOrUnknown(data['step']!, _stepMeta),
      );
    }
    if (data.containsKey('stability')) {
      context.handle(
        _stabilityMeta,
        stability.isAcceptableOrUnknown(data['stability']!, _stabilityMeta),
      );
    }
    if (data.containsKey('difficulty')) {
      context.handle(
        _difficultyMeta,
        difficulty.isAcceptableOrUnknown(data['difficulty']!, _difficultyMeta),
      );
    }
    if (data.containsKey('due_millis')) {
      context.handle(
        _dueMillisMeta,
        dueMillis.isAcceptableOrUnknown(data['due_millis']!, _dueMillisMeta),
      );
    } else if (isInserting) {
      context.missing(_dueMillisMeta);
    }
    if (data.containsKey('last_review_millis')) {
      context.handle(
        _lastReviewMillisMeta,
        lastReviewMillis.isAcceptableOrUnknown(
          data['last_review_millis']!,
          _lastReviewMillisMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  StudyCard map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StudyCard(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      poemKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}poem_key'],
      )!,
      state: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}state'],
      )!,
      step: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}step'],
      ),
      stability: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}stability'],
      ),
      difficulty: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}difficulty'],
      ),
      dueMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}due_millis'],
      )!,
      lastReviewMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_review_millis'],
      ),
    );
  }

  @override
  $StudyCardsTable createAlias(String alias) {
    return $StudyCardsTable(attachedDatabase, alias);
  }
}

class StudyCard extends DataClass implements Insertable<StudyCard> {
  final int id;

  /// Stable poem identity from the corpus builder, not a local row id.
  final String poemKey;

  /// FSRS `State` value.
  final int state;
  final int? step;
  final double? stability;
  final double? difficulty;

  /// UTC epoch milliseconds. Integers keep due-ordering exact.
  final int dueMillis;
  final int? lastReviewMillis;
  const StudyCard({
    required this.id,
    required this.poemKey,
    required this.state,
    this.step,
    this.stability,
    this.difficulty,
    required this.dueMillis,
    this.lastReviewMillis,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['poem_key'] = Variable<String>(poemKey);
    map['state'] = Variable<int>(state);
    if (!nullToAbsent || step != null) {
      map['step'] = Variable<int>(step);
    }
    if (!nullToAbsent || stability != null) {
      map['stability'] = Variable<double>(stability);
    }
    if (!nullToAbsent || difficulty != null) {
      map['difficulty'] = Variable<double>(difficulty);
    }
    map['due_millis'] = Variable<int>(dueMillis);
    if (!nullToAbsent || lastReviewMillis != null) {
      map['last_review_millis'] = Variable<int>(lastReviewMillis);
    }
    return map;
  }

  StudyCardsCompanion toCompanion(bool nullToAbsent) {
    return StudyCardsCompanion(
      id: Value(id),
      poemKey: Value(poemKey),
      state: Value(state),
      step: step == null && nullToAbsent ? const Value.absent() : Value(step),
      stability: stability == null && nullToAbsent
          ? const Value.absent()
          : Value(stability),
      difficulty: difficulty == null && nullToAbsent
          ? const Value.absent()
          : Value(difficulty),
      dueMillis: Value(dueMillis),
      lastReviewMillis: lastReviewMillis == null && nullToAbsent
          ? const Value.absent()
          : Value(lastReviewMillis),
    );
  }

  factory StudyCard.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StudyCard(
      id: serializer.fromJson<int>(json['id']),
      poemKey: serializer.fromJson<String>(json['poemKey']),
      state: serializer.fromJson<int>(json['state']),
      step: serializer.fromJson<int?>(json['step']),
      stability: serializer.fromJson<double?>(json['stability']),
      difficulty: serializer.fromJson<double?>(json['difficulty']),
      dueMillis: serializer.fromJson<int>(json['dueMillis']),
      lastReviewMillis: serializer.fromJson<int?>(json['lastReviewMillis']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'poemKey': serializer.toJson<String>(poemKey),
      'state': serializer.toJson<int>(state),
      'step': serializer.toJson<int?>(step),
      'stability': serializer.toJson<double?>(stability),
      'difficulty': serializer.toJson<double?>(difficulty),
      'dueMillis': serializer.toJson<int>(dueMillis),
      'lastReviewMillis': serializer.toJson<int?>(lastReviewMillis),
    };
  }

  StudyCard copyWith({
    int? id,
    String? poemKey,
    int? state,
    Value<int?> step = const Value.absent(),
    Value<double?> stability = const Value.absent(),
    Value<double?> difficulty = const Value.absent(),
    int? dueMillis,
    Value<int?> lastReviewMillis = const Value.absent(),
  }) => StudyCard(
    id: id ?? this.id,
    poemKey: poemKey ?? this.poemKey,
    state: state ?? this.state,
    step: step.present ? step.value : this.step,
    stability: stability.present ? stability.value : this.stability,
    difficulty: difficulty.present ? difficulty.value : this.difficulty,
    dueMillis: dueMillis ?? this.dueMillis,
    lastReviewMillis: lastReviewMillis.present
        ? lastReviewMillis.value
        : this.lastReviewMillis,
  );
  StudyCard copyWithCompanion(StudyCardsCompanion data) {
    return StudyCard(
      id: data.id.present ? data.id.value : this.id,
      poemKey: data.poemKey.present ? data.poemKey.value : this.poemKey,
      state: data.state.present ? data.state.value : this.state,
      step: data.step.present ? data.step.value : this.step,
      stability: data.stability.present ? data.stability.value : this.stability,
      difficulty: data.difficulty.present
          ? data.difficulty.value
          : this.difficulty,
      dueMillis: data.dueMillis.present ? data.dueMillis.value : this.dueMillis,
      lastReviewMillis: data.lastReviewMillis.present
          ? data.lastReviewMillis.value
          : this.lastReviewMillis,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StudyCard(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('state: $state, ')
          ..write('step: $step, ')
          ..write('stability: $stability, ')
          ..write('difficulty: $difficulty, ')
          ..write('dueMillis: $dueMillis, ')
          ..write('lastReviewMillis: $lastReviewMillis')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    poemKey,
    state,
    step,
    stability,
    difficulty,
    dueMillis,
    lastReviewMillis,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StudyCard &&
          other.id == this.id &&
          other.poemKey == this.poemKey &&
          other.state == this.state &&
          other.step == this.step &&
          other.stability == this.stability &&
          other.difficulty == this.difficulty &&
          other.dueMillis == this.dueMillis &&
          other.lastReviewMillis == this.lastReviewMillis);
}

class StudyCardsCompanion extends UpdateCompanion<StudyCard> {
  final Value<int> id;
  final Value<String> poemKey;
  final Value<int> state;
  final Value<int?> step;
  final Value<double?> stability;
  final Value<double?> difficulty;
  final Value<int> dueMillis;
  final Value<int?> lastReviewMillis;
  const StudyCardsCompanion({
    this.id = const Value.absent(),
    this.poemKey = const Value.absent(),
    this.state = const Value.absent(),
    this.step = const Value.absent(),
    this.stability = const Value.absent(),
    this.difficulty = const Value.absent(),
    this.dueMillis = const Value.absent(),
    this.lastReviewMillis = const Value.absent(),
  });
  StudyCardsCompanion.insert({
    this.id = const Value.absent(),
    required String poemKey,
    required int state,
    this.step = const Value.absent(),
    this.stability = const Value.absent(),
    this.difficulty = const Value.absent(),
    required int dueMillis,
    this.lastReviewMillis = const Value.absent(),
  }) : poemKey = Value(poemKey),
       state = Value(state),
       dueMillis = Value(dueMillis);
  static Insertable<StudyCard> custom({
    Expression<int>? id,
    Expression<String>? poemKey,
    Expression<int>? state,
    Expression<int>? step,
    Expression<double>? stability,
    Expression<double>? difficulty,
    Expression<int>? dueMillis,
    Expression<int>? lastReviewMillis,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (poemKey != null) 'poem_key': poemKey,
      if (state != null) 'state': state,
      if (step != null) 'step': step,
      if (stability != null) 'stability': stability,
      if (difficulty != null) 'difficulty': difficulty,
      if (dueMillis != null) 'due_millis': dueMillis,
      if (lastReviewMillis != null) 'last_review_millis': lastReviewMillis,
    });
  }

  StudyCardsCompanion copyWith({
    Value<int>? id,
    Value<String>? poemKey,
    Value<int>? state,
    Value<int?>? step,
    Value<double?>? stability,
    Value<double?>? difficulty,
    Value<int>? dueMillis,
    Value<int?>? lastReviewMillis,
  }) {
    return StudyCardsCompanion(
      id: id ?? this.id,
      poemKey: poemKey ?? this.poemKey,
      state: state ?? this.state,
      step: step ?? this.step,
      stability: stability ?? this.stability,
      difficulty: difficulty ?? this.difficulty,
      dueMillis: dueMillis ?? this.dueMillis,
      lastReviewMillis: lastReviewMillis ?? this.lastReviewMillis,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (poemKey.present) {
      map['poem_key'] = Variable<String>(poemKey.value);
    }
    if (state.present) {
      map['state'] = Variable<int>(state.value);
    }
    if (step.present) {
      map['step'] = Variable<int>(step.value);
    }
    if (stability.present) {
      map['stability'] = Variable<double>(stability.value);
    }
    if (difficulty.present) {
      map['difficulty'] = Variable<double>(difficulty.value);
    }
    if (dueMillis.present) {
      map['due_millis'] = Variable<int>(dueMillis.value);
    }
    if (lastReviewMillis.present) {
      map['last_review_millis'] = Variable<int>(lastReviewMillis.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StudyCardsCompanion(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('state: $state, ')
          ..write('step: $step, ')
          ..write('stability: $stability, ')
          ..write('difficulty: $difficulty, ')
          ..write('dueMillis: $dueMillis, ')
          ..write('lastReviewMillis: $lastReviewMillis')
          ..write(')'))
        .toString();
  }
}

class $StudyReviewLogsTable extends StudyReviewLogs
    with TableInfo<$StudyReviewLogsTable, StudyReviewLog> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StudyReviewLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _cardIdMeta = const VerificationMeta('cardId');
  @override
  late final GeneratedColumn<int> cardId = GeneratedColumn<int>(
    'card_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES study_cards (id)',
    ),
  );
  static const VerificationMeta _ratingMeta = const VerificationMeta('rating');
  @override
  late final GeneratedColumn<int> rating = GeneratedColumn<int>(
    'rating',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _reviewMillisMeta = const VerificationMeta(
    'reviewMillis',
  );
  @override
  late final GeneratedColumn<int> reviewMillis = GeneratedColumn<int>(
    'review_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _reviewDurationMillisMeta =
      const VerificationMeta('reviewDurationMillis');
  @override
  late final GeneratedColumn<int> reviewDurationMillis = GeneratedColumn<int>(
    'review_duration_millis',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    cardId,
    rating,
    reviewMillis,
    reviewDurationMillis,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'study_review_logs';
  @override
  VerificationContext validateIntegrity(
    Insertable<StudyReviewLog> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('card_id')) {
      context.handle(
        _cardIdMeta,
        cardId.isAcceptableOrUnknown(data['card_id']!, _cardIdMeta),
      );
    } else if (isInserting) {
      context.missing(_cardIdMeta);
    }
    if (data.containsKey('rating')) {
      context.handle(
        _ratingMeta,
        rating.isAcceptableOrUnknown(data['rating']!, _ratingMeta),
      );
    } else if (isInserting) {
      context.missing(_ratingMeta);
    }
    if (data.containsKey('review_millis')) {
      context.handle(
        _reviewMillisMeta,
        reviewMillis.isAcceptableOrUnknown(
          data['review_millis']!,
          _reviewMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_reviewMillisMeta);
    }
    if (data.containsKey('review_duration_millis')) {
      context.handle(
        _reviewDurationMillisMeta,
        reviewDurationMillis.isAcceptableOrUnknown(
          data['review_duration_millis']!,
          _reviewDurationMillisMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  StudyReviewLog map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StudyReviewLog(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      cardId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}card_id'],
      )!,
      rating: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}rating'],
      )!,
      reviewMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}review_millis'],
      )!,
      reviewDurationMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}review_duration_millis'],
      ),
    );
  }

  @override
  $StudyReviewLogsTable createAlias(String alias) {
    return $StudyReviewLogsTable(attachedDatabase, alias);
  }
}

class StudyReviewLog extends DataClass implements Insertable<StudyReviewLog> {
  final int id;
  final int cardId;

  /// FSRS `Rating` value.
  final int rating;

  /// UTC epoch milliseconds.
  final int reviewMillis;
  final int? reviewDurationMillis;
  const StudyReviewLog({
    required this.id,
    required this.cardId,
    required this.rating,
    required this.reviewMillis,
    this.reviewDurationMillis,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['card_id'] = Variable<int>(cardId);
    map['rating'] = Variable<int>(rating);
    map['review_millis'] = Variable<int>(reviewMillis);
    if (!nullToAbsent || reviewDurationMillis != null) {
      map['review_duration_millis'] = Variable<int>(reviewDurationMillis);
    }
    return map;
  }

  StudyReviewLogsCompanion toCompanion(bool nullToAbsent) {
    return StudyReviewLogsCompanion(
      id: Value(id),
      cardId: Value(cardId),
      rating: Value(rating),
      reviewMillis: Value(reviewMillis),
      reviewDurationMillis: reviewDurationMillis == null && nullToAbsent
          ? const Value.absent()
          : Value(reviewDurationMillis),
    );
  }

  factory StudyReviewLog.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StudyReviewLog(
      id: serializer.fromJson<int>(json['id']),
      cardId: serializer.fromJson<int>(json['cardId']),
      rating: serializer.fromJson<int>(json['rating']),
      reviewMillis: serializer.fromJson<int>(json['reviewMillis']),
      reviewDurationMillis: serializer.fromJson<int?>(
        json['reviewDurationMillis'],
      ),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'cardId': serializer.toJson<int>(cardId),
      'rating': serializer.toJson<int>(rating),
      'reviewMillis': serializer.toJson<int>(reviewMillis),
      'reviewDurationMillis': serializer.toJson<int?>(reviewDurationMillis),
    };
  }

  StudyReviewLog copyWith({
    int? id,
    int? cardId,
    int? rating,
    int? reviewMillis,
    Value<int?> reviewDurationMillis = const Value.absent(),
  }) => StudyReviewLog(
    id: id ?? this.id,
    cardId: cardId ?? this.cardId,
    rating: rating ?? this.rating,
    reviewMillis: reviewMillis ?? this.reviewMillis,
    reviewDurationMillis: reviewDurationMillis.present
        ? reviewDurationMillis.value
        : this.reviewDurationMillis,
  );
  StudyReviewLog copyWithCompanion(StudyReviewLogsCompanion data) {
    return StudyReviewLog(
      id: data.id.present ? data.id.value : this.id,
      cardId: data.cardId.present ? data.cardId.value : this.cardId,
      rating: data.rating.present ? data.rating.value : this.rating,
      reviewMillis: data.reviewMillis.present
          ? data.reviewMillis.value
          : this.reviewMillis,
      reviewDurationMillis: data.reviewDurationMillis.present
          ? data.reviewDurationMillis.value
          : this.reviewDurationMillis,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StudyReviewLog(')
          ..write('id: $id, ')
          ..write('cardId: $cardId, ')
          ..write('rating: $rating, ')
          ..write('reviewMillis: $reviewMillis, ')
          ..write('reviewDurationMillis: $reviewDurationMillis')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, cardId, rating, reviewMillis, reviewDurationMillis);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StudyReviewLog &&
          other.id == this.id &&
          other.cardId == this.cardId &&
          other.rating == this.rating &&
          other.reviewMillis == this.reviewMillis &&
          other.reviewDurationMillis == this.reviewDurationMillis);
}

class StudyReviewLogsCompanion extends UpdateCompanion<StudyReviewLog> {
  final Value<int> id;
  final Value<int> cardId;
  final Value<int> rating;
  final Value<int> reviewMillis;
  final Value<int?> reviewDurationMillis;
  const StudyReviewLogsCompanion({
    this.id = const Value.absent(),
    this.cardId = const Value.absent(),
    this.rating = const Value.absent(),
    this.reviewMillis = const Value.absent(),
    this.reviewDurationMillis = const Value.absent(),
  });
  StudyReviewLogsCompanion.insert({
    this.id = const Value.absent(),
    required int cardId,
    required int rating,
    required int reviewMillis,
    this.reviewDurationMillis = const Value.absent(),
  }) : cardId = Value(cardId),
       rating = Value(rating),
       reviewMillis = Value(reviewMillis);
  static Insertable<StudyReviewLog> custom({
    Expression<int>? id,
    Expression<int>? cardId,
    Expression<int>? rating,
    Expression<int>? reviewMillis,
    Expression<int>? reviewDurationMillis,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (cardId != null) 'card_id': cardId,
      if (rating != null) 'rating': rating,
      if (reviewMillis != null) 'review_millis': reviewMillis,
      if (reviewDurationMillis != null)
        'review_duration_millis': reviewDurationMillis,
    });
  }

  StudyReviewLogsCompanion copyWith({
    Value<int>? id,
    Value<int>? cardId,
    Value<int>? rating,
    Value<int>? reviewMillis,
    Value<int?>? reviewDurationMillis,
  }) {
    return StudyReviewLogsCompanion(
      id: id ?? this.id,
      cardId: cardId ?? this.cardId,
      rating: rating ?? this.rating,
      reviewMillis: reviewMillis ?? this.reviewMillis,
      reviewDurationMillis: reviewDurationMillis ?? this.reviewDurationMillis,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (cardId.present) {
      map['card_id'] = Variable<int>(cardId.value);
    }
    if (rating.present) {
      map['rating'] = Variable<int>(rating.value);
    }
    if (reviewMillis.present) {
      map['review_millis'] = Variable<int>(reviewMillis.value);
    }
    if (reviewDurationMillis.present) {
      map['review_duration_millis'] = Variable<int>(reviewDurationMillis.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StudyReviewLogsCompanion(')
          ..write('id: $id, ')
          ..write('cardId: $cardId, ')
          ..write('rating: $rating, ')
          ..write('reviewMillis: $reviewMillis, ')
          ..write('reviewDurationMillis: $reviewDurationMillis')
          ..write(')'))
        .toString();
  }
}

class $StudyChunksTable extends StudyChunks
    with TableInfo<$StudyChunksTable, StudyChunk> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StudyChunksTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _poemKeyMeta = const VerificationMeta(
    'poemKey',
  );
  @override
  late final GeneratedColumn<String> poemKey = GeneratedColumn<String>(
    'poem_key',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 256,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _chunkIndexMeta = const VerificationMeta(
    'chunkIndex',
  );
  @override
  late final GeneratedColumn<int> chunkIndex = GeneratedColumn<int>(
    'chunk_index',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _startTokenMeta = const VerificationMeta(
    'startToken',
  );
  @override
  late final GeneratedColumn<int> startToken = GeneratedColumn<int>(
    'start_token',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _endTokenMeta = const VerificationMeta(
    'endToken',
  );
  @override
  late final GeneratedColumn<int> endToken = GeneratedColumn<int>(
    'end_token',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _startLineMeta = const VerificationMeta(
    'startLine',
  );
  @override
  late final GeneratedColumn<int> startLine = GeneratedColumn<int>(
    'start_line',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _endLineMeta = const VerificationMeta(
    'endLine',
  );
  @override
  late final GeneratedColumn<int> endLine = GeneratedColumn<int>(
    'end_line',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _excerptMeta = const VerificationMeta(
    'excerpt',
  );
  @override
  late final GeneratedColumn<String> excerpt = GeneratedColumn<String>(
    'excerpt',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _wrongWordsCountMeta = const VerificationMeta(
    'wrongWordsCount',
  );
  @override
  late final GeneratedColumn<int> wrongWordsCount = GeneratedColumn<int>(
    'wrong_words_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _totalWordsCountMeta = const VerificationMeta(
    'totalWordsCount',
  );
  @override
  late final GeneratedColumn<int> totalWordsCount = GeneratedColumn<int>(
    'total_words_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastScoreMeta = const VerificationMeta(
    'lastScore',
  );
  @override
  late final GeneratedColumn<double> lastScore = GeneratedColumn<double>(
    'last_score',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _lastMistakesJsonMeta = const VerificationMeta(
    'lastMistakesJson',
  );
  @override
  late final GeneratedColumn<String> lastMistakesJson = GeneratedColumn<String>(
    'last_mistakes_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _stateMeta = const VerificationMeta('state');
  @override
  late final GeneratedColumn<int> state = GeneratedColumn<int>(
    'state',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _stepMeta = const VerificationMeta('step');
  @override
  late final GeneratedColumn<int> step = GeneratedColumn<int>(
    'step',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _stabilityMeta = const VerificationMeta(
    'stability',
  );
  @override
  late final GeneratedColumn<double> stability = GeneratedColumn<double>(
    'stability',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _difficultyMeta = const VerificationMeta(
    'difficulty',
  );
  @override
  late final GeneratedColumn<double> difficulty = GeneratedColumn<double>(
    'difficulty',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _dueMillisMeta = const VerificationMeta(
    'dueMillis',
  );
  @override
  late final GeneratedColumn<int> dueMillis = GeneratedColumn<int>(
    'due_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastReviewMillisMeta = const VerificationMeta(
    'lastReviewMillis',
  );
  @override
  late final GeneratedColumn<int> lastReviewMillis = GeneratedColumn<int>(
    'last_review_millis',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _updatedAtMillisMeta = const VerificationMeta(
    'updatedAtMillis',
  );
  @override
  late final GeneratedColumn<int> updatedAtMillis = GeneratedColumn<int>(
    'updated_at_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    poemKey,
    chunkIndex,
    startToken,
    endToken,
    startLine,
    endLine,
    excerpt,
    status,
    wrongWordsCount,
    totalWordsCount,
    lastScore,
    lastMistakesJson,
    state,
    step,
    stability,
    difficulty,
    dueMillis,
    lastReviewMillis,
    updatedAtMillis,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'study_chunks';
  @override
  VerificationContext validateIntegrity(
    Insertable<StudyChunk> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('poem_key')) {
      context.handle(
        _poemKeyMeta,
        poemKey.isAcceptableOrUnknown(data['poem_key']!, _poemKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_poemKeyMeta);
    }
    if (data.containsKey('chunk_index')) {
      context.handle(
        _chunkIndexMeta,
        chunkIndex.isAcceptableOrUnknown(data['chunk_index']!, _chunkIndexMeta),
      );
    } else if (isInserting) {
      context.missing(_chunkIndexMeta);
    }
    if (data.containsKey('start_token')) {
      context.handle(
        _startTokenMeta,
        startToken.isAcceptableOrUnknown(data['start_token']!, _startTokenMeta),
      );
    } else if (isInserting) {
      context.missing(_startTokenMeta);
    }
    if (data.containsKey('end_token')) {
      context.handle(
        _endTokenMeta,
        endToken.isAcceptableOrUnknown(data['end_token']!, _endTokenMeta),
      );
    } else if (isInserting) {
      context.missing(_endTokenMeta);
    }
    if (data.containsKey('start_line')) {
      context.handle(
        _startLineMeta,
        startLine.isAcceptableOrUnknown(data['start_line']!, _startLineMeta),
      );
    } else if (isInserting) {
      context.missing(_startLineMeta);
    }
    if (data.containsKey('end_line')) {
      context.handle(
        _endLineMeta,
        endLine.isAcceptableOrUnknown(data['end_line']!, _endLineMeta),
      );
    } else if (isInserting) {
      context.missing(_endLineMeta);
    }
    if (data.containsKey('excerpt')) {
      context.handle(
        _excerptMeta,
        excerpt.isAcceptableOrUnknown(data['excerpt']!, _excerptMeta),
      );
    } else if (isInserting) {
      context.missing(_excerptMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    } else if (isInserting) {
      context.missing(_statusMeta);
    }
    if (data.containsKey('wrong_words_count')) {
      context.handle(
        _wrongWordsCountMeta,
        wrongWordsCount.isAcceptableOrUnknown(
          data['wrong_words_count']!,
          _wrongWordsCountMeta,
        ),
      );
    }
    if (data.containsKey('total_words_count')) {
      context.handle(
        _totalWordsCountMeta,
        totalWordsCount.isAcceptableOrUnknown(
          data['total_words_count']!,
          _totalWordsCountMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_totalWordsCountMeta);
    }
    if (data.containsKey('last_score')) {
      context.handle(
        _lastScoreMeta,
        lastScore.isAcceptableOrUnknown(data['last_score']!, _lastScoreMeta),
      );
    }
    if (data.containsKey('last_mistakes_json')) {
      context.handle(
        _lastMistakesJsonMeta,
        lastMistakesJson.isAcceptableOrUnknown(
          data['last_mistakes_json']!,
          _lastMistakesJsonMeta,
        ),
      );
    }
    if (data.containsKey('state')) {
      context.handle(
        _stateMeta,
        state.isAcceptableOrUnknown(data['state']!, _stateMeta),
      );
    } else if (isInserting) {
      context.missing(_stateMeta);
    }
    if (data.containsKey('step')) {
      context.handle(
        _stepMeta,
        step.isAcceptableOrUnknown(data['step']!, _stepMeta),
      );
    }
    if (data.containsKey('stability')) {
      context.handle(
        _stabilityMeta,
        stability.isAcceptableOrUnknown(data['stability']!, _stabilityMeta),
      );
    }
    if (data.containsKey('difficulty')) {
      context.handle(
        _difficultyMeta,
        difficulty.isAcceptableOrUnknown(data['difficulty']!, _difficultyMeta),
      );
    }
    if (data.containsKey('due_millis')) {
      context.handle(
        _dueMillisMeta,
        dueMillis.isAcceptableOrUnknown(data['due_millis']!, _dueMillisMeta),
      );
    } else if (isInserting) {
      context.missing(_dueMillisMeta);
    }
    if (data.containsKey('last_review_millis')) {
      context.handle(
        _lastReviewMillisMeta,
        lastReviewMillis.isAcceptableOrUnknown(
          data['last_review_millis']!,
          _lastReviewMillisMeta,
        ),
      );
    }
    if (data.containsKey('updated_at_millis')) {
      context.handle(
        _updatedAtMillisMeta,
        updatedAtMillis.isAcceptableOrUnknown(
          data['updated_at_millis']!,
          _updatedAtMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMillisMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  StudyChunk map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StudyChunk(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      poemKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}poem_key'],
      )!,
      chunkIndex: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}chunk_index'],
      )!,
      startToken: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}start_token'],
      )!,
      endToken: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}end_token'],
      )!,
      startLine: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}start_line'],
      )!,
      endLine: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}end_line'],
      )!,
      excerpt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}excerpt'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      wrongWordsCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}wrong_words_count'],
      )!,
      totalWordsCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}total_words_count'],
      )!,
      lastScore: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}last_score'],
      )!,
      lastMistakesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_mistakes_json'],
      ),
      state: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}state'],
      )!,
      step: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}step'],
      ),
      stability: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}stability'],
      ),
      difficulty: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}difficulty'],
      ),
      dueMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}due_millis'],
      )!,
      lastReviewMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_review_millis'],
      ),
      updatedAtMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at_millis'],
      )!,
    );
  }

  @override
  $StudyChunksTable createAlias(String alias) {
    return $StudyChunksTable(attachedDatabase, alias);
  }
}

class StudyChunk extends DataClass implements Insertable<StudyChunk> {
  final int id;

  /// Stable poem identity matching `StudyCards.poemKey`.
  final String poemKey;

  /// Zero-based chunk index within the poem.
  final int chunkIndex;

  /// Inclusive start token index in the normalized poem.
  final int startToken;

  /// Exclusive end token index in the normalized poem.
  final int endToken;

  /// Zero-based inclusive first line index.
  final int startLine;

  /// Zero-based inclusive last line index.
  final int endLine;

  /// Short opening line preview of the chunk.
  final String excerpt;

  /// Learning status: `mistake`, `unlearned`, or `mastered`.
  final String status;

  /// Number of wrong/skipped/substituted words in the latest attempt.
  final int wrongWordsCount;

  /// Total words in this chunk.
  final int totalWordsCount;

  /// Accuracy of the latest attempt in [0.0, 1.0].
  final double lastScore;

  /// Compact JSON of the latest word mistakes, null when none.
  final String? lastMistakesJson;

  /// FSRS `State` value.
  final int state;
  final int? step;
  final double? stability;
  final double? difficulty;

  /// UTC epoch milliseconds when this chunk is next due for review.
  final int dueMillis;
  final int? lastReviewMillis;

  /// UTC epoch milliseconds of the latest update to this chunk.
  final int updatedAtMillis;
  const StudyChunk({
    required this.id,
    required this.poemKey,
    required this.chunkIndex,
    required this.startToken,
    required this.endToken,
    required this.startLine,
    required this.endLine,
    required this.excerpt,
    required this.status,
    required this.wrongWordsCount,
    required this.totalWordsCount,
    required this.lastScore,
    this.lastMistakesJson,
    required this.state,
    this.step,
    this.stability,
    this.difficulty,
    required this.dueMillis,
    this.lastReviewMillis,
    required this.updatedAtMillis,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['poem_key'] = Variable<String>(poemKey);
    map['chunk_index'] = Variable<int>(chunkIndex);
    map['start_token'] = Variable<int>(startToken);
    map['end_token'] = Variable<int>(endToken);
    map['start_line'] = Variable<int>(startLine);
    map['end_line'] = Variable<int>(endLine);
    map['excerpt'] = Variable<String>(excerpt);
    map['status'] = Variable<String>(status);
    map['wrong_words_count'] = Variable<int>(wrongWordsCount);
    map['total_words_count'] = Variable<int>(totalWordsCount);
    map['last_score'] = Variable<double>(lastScore);
    if (!nullToAbsent || lastMistakesJson != null) {
      map['last_mistakes_json'] = Variable<String>(lastMistakesJson);
    }
    map['state'] = Variable<int>(state);
    if (!nullToAbsent || step != null) {
      map['step'] = Variable<int>(step);
    }
    if (!nullToAbsent || stability != null) {
      map['stability'] = Variable<double>(stability);
    }
    if (!nullToAbsent || difficulty != null) {
      map['difficulty'] = Variable<double>(difficulty);
    }
    map['due_millis'] = Variable<int>(dueMillis);
    if (!nullToAbsent || lastReviewMillis != null) {
      map['last_review_millis'] = Variable<int>(lastReviewMillis);
    }
    map['updated_at_millis'] = Variable<int>(updatedAtMillis);
    return map;
  }

  StudyChunksCompanion toCompanion(bool nullToAbsent) {
    return StudyChunksCompanion(
      id: Value(id),
      poemKey: Value(poemKey),
      chunkIndex: Value(chunkIndex),
      startToken: Value(startToken),
      endToken: Value(endToken),
      startLine: Value(startLine),
      endLine: Value(endLine),
      excerpt: Value(excerpt),
      status: Value(status),
      wrongWordsCount: Value(wrongWordsCount),
      totalWordsCount: Value(totalWordsCount),
      lastScore: Value(lastScore),
      lastMistakesJson: lastMistakesJson == null && nullToAbsent
          ? const Value.absent()
          : Value(lastMistakesJson),
      state: Value(state),
      step: step == null && nullToAbsent ? const Value.absent() : Value(step),
      stability: stability == null && nullToAbsent
          ? const Value.absent()
          : Value(stability),
      difficulty: difficulty == null && nullToAbsent
          ? const Value.absent()
          : Value(difficulty),
      dueMillis: Value(dueMillis),
      lastReviewMillis: lastReviewMillis == null && nullToAbsent
          ? const Value.absent()
          : Value(lastReviewMillis),
      updatedAtMillis: Value(updatedAtMillis),
    );
  }

  factory StudyChunk.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StudyChunk(
      id: serializer.fromJson<int>(json['id']),
      poemKey: serializer.fromJson<String>(json['poemKey']),
      chunkIndex: serializer.fromJson<int>(json['chunkIndex']),
      startToken: serializer.fromJson<int>(json['startToken']),
      endToken: serializer.fromJson<int>(json['endToken']),
      startLine: serializer.fromJson<int>(json['startLine']),
      endLine: serializer.fromJson<int>(json['endLine']),
      excerpt: serializer.fromJson<String>(json['excerpt']),
      status: serializer.fromJson<String>(json['status']),
      wrongWordsCount: serializer.fromJson<int>(json['wrongWordsCount']),
      totalWordsCount: serializer.fromJson<int>(json['totalWordsCount']),
      lastScore: serializer.fromJson<double>(json['lastScore']),
      lastMistakesJson: serializer.fromJson<String?>(json['lastMistakesJson']),
      state: serializer.fromJson<int>(json['state']),
      step: serializer.fromJson<int?>(json['step']),
      stability: serializer.fromJson<double?>(json['stability']),
      difficulty: serializer.fromJson<double?>(json['difficulty']),
      dueMillis: serializer.fromJson<int>(json['dueMillis']),
      lastReviewMillis: serializer.fromJson<int?>(json['lastReviewMillis']),
      updatedAtMillis: serializer.fromJson<int>(json['updatedAtMillis']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'poemKey': serializer.toJson<String>(poemKey),
      'chunkIndex': serializer.toJson<int>(chunkIndex),
      'startToken': serializer.toJson<int>(startToken),
      'endToken': serializer.toJson<int>(endToken),
      'startLine': serializer.toJson<int>(startLine),
      'endLine': serializer.toJson<int>(endLine),
      'excerpt': serializer.toJson<String>(excerpt),
      'status': serializer.toJson<String>(status),
      'wrongWordsCount': serializer.toJson<int>(wrongWordsCount),
      'totalWordsCount': serializer.toJson<int>(totalWordsCount),
      'lastScore': serializer.toJson<double>(lastScore),
      'lastMistakesJson': serializer.toJson<String?>(lastMistakesJson),
      'state': serializer.toJson<int>(state),
      'step': serializer.toJson<int?>(step),
      'stability': serializer.toJson<double?>(stability),
      'difficulty': serializer.toJson<double?>(difficulty),
      'dueMillis': serializer.toJson<int>(dueMillis),
      'lastReviewMillis': serializer.toJson<int?>(lastReviewMillis),
      'updatedAtMillis': serializer.toJson<int>(updatedAtMillis),
    };
  }

  StudyChunk copyWith({
    int? id,
    String? poemKey,
    int? chunkIndex,
    int? startToken,
    int? endToken,
    int? startLine,
    int? endLine,
    String? excerpt,
    String? status,
    int? wrongWordsCount,
    int? totalWordsCount,
    double? lastScore,
    Value<String?> lastMistakesJson = const Value.absent(),
    int? state,
    Value<int?> step = const Value.absent(),
    Value<double?> stability = const Value.absent(),
    Value<double?> difficulty = const Value.absent(),
    int? dueMillis,
    Value<int?> lastReviewMillis = const Value.absent(),
    int? updatedAtMillis,
  }) => StudyChunk(
    id: id ?? this.id,
    poemKey: poemKey ?? this.poemKey,
    chunkIndex: chunkIndex ?? this.chunkIndex,
    startToken: startToken ?? this.startToken,
    endToken: endToken ?? this.endToken,
    startLine: startLine ?? this.startLine,
    endLine: endLine ?? this.endLine,
    excerpt: excerpt ?? this.excerpt,
    status: status ?? this.status,
    wrongWordsCount: wrongWordsCount ?? this.wrongWordsCount,
    totalWordsCount: totalWordsCount ?? this.totalWordsCount,
    lastScore: lastScore ?? this.lastScore,
    lastMistakesJson: lastMistakesJson.present
        ? lastMistakesJson.value
        : this.lastMistakesJson,
    state: state ?? this.state,
    step: step.present ? step.value : this.step,
    stability: stability.present ? stability.value : this.stability,
    difficulty: difficulty.present ? difficulty.value : this.difficulty,
    dueMillis: dueMillis ?? this.dueMillis,
    lastReviewMillis: lastReviewMillis.present
        ? lastReviewMillis.value
        : this.lastReviewMillis,
    updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
  );
  StudyChunk copyWithCompanion(StudyChunksCompanion data) {
    return StudyChunk(
      id: data.id.present ? data.id.value : this.id,
      poemKey: data.poemKey.present ? data.poemKey.value : this.poemKey,
      chunkIndex: data.chunkIndex.present
          ? data.chunkIndex.value
          : this.chunkIndex,
      startToken: data.startToken.present
          ? data.startToken.value
          : this.startToken,
      endToken: data.endToken.present ? data.endToken.value : this.endToken,
      startLine: data.startLine.present ? data.startLine.value : this.startLine,
      endLine: data.endLine.present ? data.endLine.value : this.endLine,
      excerpt: data.excerpt.present ? data.excerpt.value : this.excerpt,
      status: data.status.present ? data.status.value : this.status,
      wrongWordsCount: data.wrongWordsCount.present
          ? data.wrongWordsCount.value
          : this.wrongWordsCount,
      totalWordsCount: data.totalWordsCount.present
          ? data.totalWordsCount.value
          : this.totalWordsCount,
      lastScore: data.lastScore.present ? data.lastScore.value : this.lastScore,
      lastMistakesJson: data.lastMistakesJson.present
          ? data.lastMistakesJson.value
          : this.lastMistakesJson,
      state: data.state.present ? data.state.value : this.state,
      step: data.step.present ? data.step.value : this.step,
      stability: data.stability.present ? data.stability.value : this.stability,
      difficulty: data.difficulty.present
          ? data.difficulty.value
          : this.difficulty,
      dueMillis: data.dueMillis.present ? data.dueMillis.value : this.dueMillis,
      lastReviewMillis: data.lastReviewMillis.present
          ? data.lastReviewMillis.value
          : this.lastReviewMillis,
      updatedAtMillis: data.updatedAtMillis.present
          ? data.updatedAtMillis.value
          : this.updatedAtMillis,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StudyChunk(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('chunkIndex: $chunkIndex, ')
          ..write('startToken: $startToken, ')
          ..write('endToken: $endToken, ')
          ..write('startLine: $startLine, ')
          ..write('endLine: $endLine, ')
          ..write('excerpt: $excerpt, ')
          ..write('status: $status, ')
          ..write('wrongWordsCount: $wrongWordsCount, ')
          ..write('totalWordsCount: $totalWordsCount, ')
          ..write('lastScore: $lastScore, ')
          ..write('lastMistakesJson: $lastMistakesJson, ')
          ..write('state: $state, ')
          ..write('step: $step, ')
          ..write('stability: $stability, ')
          ..write('difficulty: $difficulty, ')
          ..write('dueMillis: $dueMillis, ')
          ..write('lastReviewMillis: $lastReviewMillis, ')
          ..write('updatedAtMillis: $updatedAtMillis')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    poemKey,
    chunkIndex,
    startToken,
    endToken,
    startLine,
    endLine,
    excerpt,
    status,
    wrongWordsCount,
    totalWordsCount,
    lastScore,
    lastMistakesJson,
    state,
    step,
    stability,
    difficulty,
    dueMillis,
    lastReviewMillis,
    updatedAtMillis,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StudyChunk &&
          other.id == this.id &&
          other.poemKey == this.poemKey &&
          other.chunkIndex == this.chunkIndex &&
          other.startToken == this.startToken &&
          other.endToken == this.endToken &&
          other.startLine == this.startLine &&
          other.endLine == this.endLine &&
          other.excerpt == this.excerpt &&
          other.status == this.status &&
          other.wrongWordsCount == this.wrongWordsCount &&
          other.totalWordsCount == this.totalWordsCount &&
          other.lastScore == this.lastScore &&
          other.lastMistakesJson == this.lastMistakesJson &&
          other.state == this.state &&
          other.step == this.step &&
          other.stability == this.stability &&
          other.difficulty == this.difficulty &&
          other.dueMillis == this.dueMillis &&
          other.lastReviewMillis == this.lastReviewMillis &&
          other.updatedAtMillis == this.updatedAtMillis);
}

class StudyChunksCompanion extends UpdateCompanion<StudyChunk> {
  final Value<int> id;
  final Value<String> poemKey;
  final Value<int> chunkIndex;
  final Value<int> startToken;
  final Value<int> endToken;
  final Value<int> startLine;
  final Value<int> endLine;
  final Value<String> excerpt;
  final Value<String> status;
  final Value<int> wrongWordsCount;
  final Value<int> totalWordsCount;
  final Value<double> lastScore;
  final Value<String?> lastMistakesJson;
  final Value<int> state;
  final Value<int?> step;
  final Value<double?> stability;
  final Value<double?> difficulty;
  final Value<int> dueMillis;
  final Value<int?> lastReviewMillis;
  final Value<int> updatedAtMillis;
  const StudyChunksCompanion({
    this.id = const Value.absent(),
    this.poemKey = const Value.absent(),
    this.chunkIndex = const Value.absent(),
    this.startToken = const Value.absent(),
    this.endToken = const Value.absent(),
    this.startLine = const Value.absent(),
    this.endLine = const Value.absent(),
    this.excerpt = const Value.absent(),
    this.status = const Value.absent(),
    this.wrongWordsCount = const Value.absent(),
    this.totalWordsCount = const Value.absent(),
    this.lastScore = const Value.absent(),
    this.lastMistakesJson = const Value.absent(),
    this.state = const Value.absent(),
    this.step = const Value.absent(),
    this.stability = const Value.absent(),
    this.difficulty = const Value.absent(),
    this.dueMillis = const Value.absent(),
    this.lastReviewMillis = const Value.absent(),
    this.updatedAtMillis = const Value.absent(),
  });
  StudyChunksCompanion.insert({
    this.id = const Value.absent(),
    required String poemKey,
    required int chunkIndex,
    required int startToken,
    required int endToken,
    required int startLine,
    required int endLine,
    required String excerpt,
    required String status,
    this.wrongWordsCount = const Value.absent(),
    required int totalWordsCount,
    this.lastScore = const Value.absent(),
    this.lastMistakesJson = const Value.absent(),
    required int state,
    this.step = const Value.absent(),
    this.stability = const Value.absent(),
    this.difficulty = const Value.absent(),
    required int dueMillis,
    this.lastReviewMillis = const Value.absent(),
    required int updatedAtMillis,
  }) : poemKey = Value(poemKey),
       chunkIndex = Value(chunkIndex),
       startToken = Value(startToken),
       endToken = Value(endToken),
       startLine = Value(startLine),
       endLine = Value(endLine),
       excerpt = Value(excerpt),
       status = Value(status),
       totalWordsCount = Value(totalWordsCount),
       state = Value(state),
       dueMillis = Value(dueMillis),
       updatedAtMillis = Value(updatedAtMillis);
  static Insertable<StudyChunk> custom({
    Expression<int>? id,
    Expression<String>? poemKey,
    Expression<int>? chunkIndex,
    Expression<int>? startToken,
    Expression<int>? endToken,
    Expression<int>? startLine,
    Expression<int>? endLine,
    Expression<String>? excerpt,
    Expression<String>? status,
    Expression<int>? wrongWordsCount,
    Expression<int>? totalWordsCount,
    Expression<double>? lastScore,
    Expression<String>? lastMistakesJson,
    Expression<int>? state,
    Expression<int>? step,
    Expression<double>? stability,
    Expression<double>? difficulty,
    Expression<int>? dueMillis,
    Expression<int>? lastReviewMillis,
    Expression<int>? updatedAtMillis,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (poemKey != null) 'poem_key': poemKey,
      if (chunkIndex != null) 'chunk_index': chunkIndex,
      if (startToken != null) 'start_token': startToken,
      if (endToken != null) 'end_token': endToken,
      if (startLine != null) 'start_line': startLine,
      if (endLine != null) 'end_line': endLine,
      if (excerpt != null) 'excerpt': excerpt,
      if (status != null) 'status': status,
      if (wrongWordsCount != null) 'wrong_words_count': wrongWordsCount,
      if (totalWordsCount != null) 'total_words_count': totalWordsCount,
      if (lastScore != null) 'last_score': lastScore,
      if (lastMistakesJson != null) 'last_mistakes_json': lastMistakesJson,
      if (state != null) 'state': state,
      if (step != null) 'step': step,
      if (stability != null) 'stability': stability,
      if (difficulty != null) 'difficulty': difficulty,
      if (dueMillis != null) 'due_millis': dueMillis,
      if (lastReviewMillis != null) 'last_review_millis': lastReviewMillis,
      if (updatedAtMillis != null) 'updated_at_millis': updatedAtMillis,
    });
  }

  StudyChunksCompanion copyWith({
    Value<int>? id,
    Value<String>? poemKey,
    Value<int>? chunkIndex,
    Value<int>? startToken,
    Value<int>? endToken,
    Value<int>? startLine,
    Value<int>? endLine,
    Value<String>? excerpt,
    Value<String>? status,
    Value<int>? wrongWordsCount,
    Value<int>? totalWordsCount,
    Value<double>? lastScore,
    Value<String?>? lastMistakesJson,
    Value<int>? state,
    Value<int?>? step,
    Value<double?>? stability,
    Value<double?>? difficulty,
    Value<int>? dueMillis,
    Value<int?>? lastReviewMillis,
    Value<int>? updatedAtMillis,
  }) {
    return StudyChunksCompanion(
      id: id ?? this.id,
      poemKey: poemKey ?? this.poemKey,
      chunkIndex: chunkIndex ?? this.chunkIndex,
      startToken: startToken ?? this.startToken,
      endToken: endToken ?? this.endToken,
      startLine: startLine ?? this.startLine,
      endLine: endLine ?? this.endLine,
      excerpt: excerpt ?? this.excerpt,
      status: status ?? this.status,
      wrongWordsCount: wrongWordsCount ?? this.wrongWordsCount,
      totalWordsCount: totalWordsCount ?? this.totalWordsCount,
      lastScore: lastScore ?? this.lastScore,
      lastMistakesJson: lastMistakesJson ?? this.lastMistakesJson,
      state: state ?? this.state,
      step: step ?? this.step,
      stability: stability ?? this.stability,
      difficulty: difficulty ?? this.difficulty,
      dueMillis: dueMillis ?? this.dueMillis,
      lastReviewMillis: lastReviewMillis ?? this.lastReviewMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (poemKey.present) {
      map['poem_key'] = Variable<String>(poemKey.value);
    }
    if (chunkIndex.present) {
      map['chunk_index'] = Variable<int>(chunkIndex.value);
    }
    if (startToken.present) {
      map['start_token'] = Variable<int>(startToken.value);
    }
    if (endToken.present) {
      map['end_token'] = Variable<int>(endToken.value);
    }
    if (startLine.present) {
      map['start_line'] = Variable<int>(startLine.value);
    }
    if (endLine.present) {
      map['end_line'] = Variable<int>(endLine.value);
    }
    if (excerpt.present) {
      map['excerpt'] = Variable<String>(excerpt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (wrongWordsCount.present) {
      map['wrong_words_count'] = Variable<int>(wrongWordsCount.value);
    }
    if (totalWordsCount.present) {
      map['total_words_count'] = Variable<int>(totalWordsCount.value);
    }
    if (lastScore.present) {
      map['last_score'] = Variable<double>(lastScore.value);
    }
    if (lastMistakesJson.present) {
      map['last_mistakes_json'] = Variable<String>(lastMistakesJson.value);
    }
    if (state.present) {
      map['state'] = Variable<int>(state.value);
    }
    if (step.present) {
      map['step'] = Variable<int>(step.value);
    }
    if (stability.present) {
      map['stability'] = Variable<double>(stability.value);
    }
    if (difficulty.present) {
      map['difficulty'] = Variable<double>(difficulty.value);
    }
    if (dueMillis.present) {
      map['due_millis'] = Variable<int>(dueMillis.value);
    }
    if (lastReviewMillis.present) {
      map['last_review_millis'] = Variable<int>(lastReviewMillis.value);
    }
    if (updatedAtMillis.present) {
      map['updated_at_millis'] = Variable<int>(updatedAtMillis.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StudyChunksCompanion(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('chunkIndex: $chunkIndex, ')
          ..write('startToken: $startToken, ')
          ..write('endToken: $endToken, ')
          ..write('startLine: $startLine, ')
          ..write('endLine: $endLine, ')
          ..write('excerpt: $excerpt, ')
          ..write('status: $status, ')
          ..write('wrongWordsCount: $wrongWordsCount, ')
          ..write('totalWordsCount: $totalWordsCount, ')
          ..write('lastScore: $lastScore, ')
          ..write('lastMistakesJson: $lastMistakesJson, ')
          ..write('state: $state, ')
          ..write('step: $step, ')
          ..write('stability: $stability, ')
          ..write('difficulty: $difficulty, ')
          ..write('dueMillis: $dueMillis, ')
          ..write('lastReviewMillis: $lastReviewMillis, ')
          ..write('updatedAtMillis: $updatedAtMillis')
          ..write(')'))
        .toString();
  }
}

class $RecentPoemsTable extends RecentPoems
    with TableInfo<$RecentPoemsTable, RecentPoem> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $RecentPoemsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _poemKeyMeta = const VerificationMeta(
    'poemKey',
  );
  @override
  late final GeneratedColumn<String> poemKey = GeneratedColumn<String>(
    'poem_key',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 256,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _poemIdMeta = const VerificationMeta('poemId');
  @override
  late final GeneratedColumn<int> poemId = GeneratedColumn<int>(
    'poem_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _authorNamesMeta = const VerificationMeta(
    'authorNames',
  );
  @override
  late final GeneratedColumn<String> authorNames = GeneratedColumn<String>(
    'author_names',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _languageMeta = const VerificationMeta(
    'language',
  );
  @override
  late final GeneratedColumn<String> language = GeneratedColumn<String>(
    'language',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 16,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lastOpenedMillisMeta = const VerificationMeta(
    'lastOpenedMillis',
  );
  @override
  late final GeneratedColumn<int> lastOpenedMillis = GeneratedColumn<int>(
    'last_opened_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    poemKey,
    poemId,
    title,
    authorNames,
    language,
    lastOpenedMillis,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'recent_poems';
  @override
  VerificationContext validateIntegrity(
    Insertable<RecentPoem> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('poem_key')) {
      context.handle(
        _poemKeyMeta,
        poemKey.isAcceptableOrUnknown(data['poem_key']!, _poemKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_poemKeyMeta);
    }
    if (data.containsKey('poem_id')) {
      context.handle(
        _poemIdMeta,
        poemId.isAcceptableOrUnknown(data['poem_id']!, _poemIdMeta),
      );
    } else if (isInserting) {
      context.missing(_poemIdMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('author_names')) {
      context.handle(
        _authorNamesMeta,
        authorNames.isAcceptableOrUnknown(
          data['author_names']!,
          _authorNamesMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_authorNamesMeta);
    }
    if (data.containsKey('language')) {
      context.handle(
        _languageMeta,
        language.isAcceptableOrUnknown(data['language']!, _languageMeta),
      );
    } else if (isInserting) {
      context.missing(_languageMeta);
    }
    if (data.containsKey('last_opened_millis')) {
      context.handle(
        _lastOpenedMillisMeta,
        lastOpenedMillis.isAcceptableOrUnknown(
          data['last_opened_millis']!,
          _lastOpenedMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_lastOpenedMillisMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {poemKey};
  @override
  RecentPoem map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return RecentPoem(
      poemKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}poem_key'],
      )!,
      poemId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}poem_id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      authorNames: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}author_names'],
      )!,
      language: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}language'],
      )!,
      lastOpenedMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_opened_millis'],
      )!,
    );
  }

  @override
  $RecentPoemsTable createAlias(String alias) {
    return $RecentPoemsTable(attachedDatabase, alias);
  }
}

class RecentPoem extends DataClass implements Insertable<RecentPoem> {
  /// Stable poem identity matching `StudyCards.poemKey`.
  final String poemKey;

  /// Database row id of the poem inside its language pack.
  final int poemId;

  /// Display title of the poem.
  final String title;

  /// Comma-separated author names.
  final String authorNames;

  /// Corpus language code (`ru`, `en`).
  final String language;

  /// UTC epoch milliseconds when the poem was last opened.
  final int lastOpenedMillis;
  const RecentPoem({
    required this.poemKey,
    required this.poemId,
    required this.title,
    required this.authorNames,
    required this.language,
    required this.lastOpenedMillis,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['poem_key'] = Variable<String>(poemKey);
    map['poem_id'] = Variable<int>(poemId);
    map['title'] = Variable<String>(title);
    map['author_names'] = Variable<String>(authorNames);
    map['language'] = Variable<String>(language);
    map['last_opened_millis'] = Variable<int>(lastOpenedMillis);
    return map;
  }

  RecentPoemsCompanion toCompanion(bool nullToAbsent) {
    return RecentPoemsCompanion(
      poemKey: Value(poemKey),
      poemId: Value(poemId),
      title: Value(title),
      authorNames: Value(authorNames),
      language: Value(language),
      lastOpenedMillis: Value(lastOpenedMillis),
    );
  }

  factory RecentPoem.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return RecentPoem(
      poemKey: serializer.fromJson<String>(json['poemKey']),
      poemId: serializer.fromJson<int>(json['poemId']),
      title: serializer.fromJson<String>(json['title']),
      authorNames: serializer.fromJson<String>(json['authorNames']),
      language: serializer.fromJson<String>(json['language']),
      lastOpenedMillis: serializer.fromJson<int>(json['lastOpenedMillis']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'poemKey': serializer.toJson<String>(poemKey),
      'poemId': serializer.toJson<int>(poemId),
      'title': serializer.toJson<String>(title),
      'authorNames': serializer.toJson<String>(authorNames),
      'language': serializer.toJson<String>(language),
      'lastOpenedMillis': serializer.toJson<int>(lastOpenedMillis),
    };
  }

  RecentPoem copyWith({
    String? poemKey,
    int? poemId,
    String? title,
    String? authorNames,
    String? language,
    int? lastOpenedMillis,
  }) => RecentPoem(
    poemKey: poemKey ?? this.poemKey,
    poemId: poemId ?? this.poemId,
    title: title ?? this.title,
    authorNames: authorNames ?? this.authorNames,
    language: language ?? this.language,
    lastOpenedMillis: lastOpenedMillis ?? this.lastOpenedMillis,
  );
  RecentPoem copyWithCompanion(RecentPoemsCompanion data) {
    return RecentPoem(
      poemKey: data.poemKey.present ? data.poemKey.value : this.poemKey,
      poemId: data.poemId.present ? data.poemId.value : this.poemId,
      title: data.title.present ? data.title.value : this.title,
      authorNames: data.authorNames.present
          ? data.authorNames.value
          : this.authorNames,
      language: data.language.present ? data.language.value : this.language,
      lastOpenedMillis: data.lastOpenedMillis.present
          ? data.lastOpenedMillis.value
          : this.lastOpenedMillis,
    );
  }

  @override
  String toString() {
    return (StringBuffer('RecentPoem(')
          ..write('poemKey: $poemKey, ')
          ..write('poemId: $poemId, ')
          ..write('title: $title, ')
          ..write('authorNames: $authorNames, ')
          ..write('language: $language, ')
          ..write('lastOpenedMillis: $lastOpenedMillis')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    poemKey,
    poemId,
    title,
    authorNames,
    language,
    lastOpenedMillis,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RecentPoem &&
          other.poemKey == this.poemKey &&
          other.poemId == this.poemId &&
          other.title == this.title &&
          other.authorNames == this.authorNames &&
          other.language == this.language &&
          other.lastOpenedMillis == this.lastOpenedMillis);
}

class RecentPoemsCompanion extends UpdateCompanion<RecentPoem> {
  final Value<String> poemKey;
  final Value<int> poemId;
  final Value<String> title;
  final Value<String> authorNames;
  final Value<String> language;
  final Value<int> lastOpenedMillis;
  final Value<int> rowid;
  const RecentPoemsCompanion({
    this.poemKey = const Value.absent(),
    this.poemId = const Value.absent(),
    this.title = const Value.absent(),
    this.authorNames = const Value.absent(),
    this.language = const Value.absent(),
    this.lastOpenedMillis = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  RecentPoemsCompanion.insert({
    required String poemKey,
    required int poemId,
    required String title,
    required String authorNames,
    required String language,
    required int lastOpenedMillis,
    this.rowid = const Value.absent(),
  }) : poemKey = Value(poemKey),
       poemId = Value(poemId),
       title = Value(title),
       authorNames = Value(authorNames),
       language = Value(language),
       lastOpenedMillis = Value(lastOpenedMillis);
  static Insertable<RecentPoem> custom({
    Expression<String>? poemKey,
    Expression<int>? poemId,
    Expression<String>? title,
    Expression<String>? authorNames,
    Expression<String>? language,
    Expression<int>? lastOpenedMillis,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (poemKey != null) 'poem_key': poemKey,
      if (poemId != null) 'poem_id': poemId,
      if (title != null) 'title': title,
      if (authorNames != null) 'author_names': authorNames,
      if (language != null) 'language': language,
      if (lastOpenedMillis != null) 'last_opened_millis': lastOpenedMillis,
      if (rowid != null) 'rowid': rowid,
    });
  }

  RecentPoemsCompanion copyWith({
    Value<String>? poemKey,
    Value<int>? poemId,
    Value<String>? title,
    Value<String>? authorNames,
    Value<String>? language,
    Value<int>? lastOpenedMillis,
    Value<int>? rowid,
  }) {
    return RecentPoemsCompanion(
      poemKey: poemKey ?? this.poemKey,
      poemId: poemId ?? this.poemId,
      title: title ?? this.title,
      authorNames: authorNames ?? this.authorNames,
      language: language ?? this.language,
      lastOpenedMillis: lastOpenedMillis ?? this.lastOpenedMillis,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (poemKey.present) {
      map['poem_key'] = Variable<String>(poemKey.value);
    }
    if (poemId.present) {
      map['poem_id'] = Variable<int>(poemId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (authorNames.present) {
      map['author_names'] = Variable<String>(authorNames.value);
    }
    if (language.present) {
      map['language'] = Variable<String>(language.value);
    }
    if (lastOpenedMillis.present) {
      map['last_opened_millis'] = Variable<int>(lastOpenedMillis.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('RecentPoemsCompanion(')
          ..write('poemKey: $poemKey, ')
          ..write('poemId: $poemId, ')
          ..write('title: $title, ')
          ..write('authorNames: $authorNames, ')
          ..write('language: $language, ')
          ..write('lastOpenedMillis: $lastOpenedMillis, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $UserPoemsTable extends UserPoems
    with TableInfo<$UserPoemsTable, UserPoem> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $UserPoemsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _poemKeyMeta = const VerificationMeta(
    'poemKey',
  );
  @override
  late final GeneratedColumn<String> poemKey = GeneratedColumn<String>(
    'poem_key',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 256,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _authorNamesMeta = const VerificationMeta(
    'authorNames',
  );
  @override
  late final GeneratedColumn<String> authorNames = GeneratedColumn<String>(
    'author_names',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
    'body',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _yearMeta = const VerificationMeta('year');
  @override
  late final GeneratedColumn<String> year = GeneratedColumn<String>(
    'year',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _languageMeta = const VerificationMeta(
    'language',
  );
  @override
  late final GeneratedColumn<String> language = GeneratedColumn<String>(
    'language',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 2,
      maxTextLength: 5,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentHashMeta = const VerificationMeta(
    'contentHash',
  );
  @override
  late final GeneratedColumn<String> contentHash = GeneratedColumn<String>(
    'content_hash',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 64,
      maxTextLength: 64,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceUrlMeta = const VerificationMeta(
    'sourceUrl',
  );
  @override
  late final GeneratedColumn<String> sourceUrl = GeneratedColumn<String>(
    'source_url',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMillisMeta = const VerificationMeta(
    'createdAtMillis',
  );
  @override
  late final GeneratedColumn<int> createdAtMillis = GeneratedColumn<int>(
    'created_at_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMillisMeta = const VerificationMeta(
    'updatedAtMillis',
  );
  @override
  late final GeneratedColumn<int> updatedAtMillis = GeneratedColumn<int>(
    'updated_at_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    poemKey,
    title,
    authorNames,
    body,
    year,
    language,
    contentHash,
    sourceUrl,
    createdAtMillis,
    updatedAtMillis,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'user_poems';
  @override
  VerificationContext validateIntegrity(
    Insertable<UserPoem> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('poem_key')) {
      context.handle(
        _poemKeyMeta,
        poemKey.isAcceptableOrUnknown(data['poem_key']!, _poemKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_poemKeyMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('author_names')) {
      context.handle(
        _authorNamesMeta,
        authorNames.isAcceptableOrUnknown(
          data['author_names']!,
          _authorNamesMeta,
        ),
      );
    }
    if (data.containsKey('body')) {
      context.handle(
        _bodyMeta,
        body.isAcceptableOrUnknown(data['body']!, _bodyMeta),
      );
    } else if (isInserting) {
      context.missing(_bodyMeta);
    }
    if (data.containsKey('year')) {
      context.handle(
        _yearMeta,
        year.isAcceptableOrUnknown(data['year']!, _yearMeta),
      );
    }
    if (data.containsKey('language')) {
      context.handle(
        _languageMeta,
        language.isAcceptableOrUnknown(data['language']!, _languageMeta),
      );
    } else if (isInserting) {
      context.missing(_languageMeta);
    }
    if (data.containsKey('content_hash')) {
      context.handle(
        _contentHashMeta,
        contentHash.isAcceptableOrUnknown(
          data['content_hash']!,
          _contentHashMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_contentHashMeta);
    }
    if (data.containsKey('source_url')) {
      context.handle(
        _sourceUrlMeta,
        sourceUrl.isAcceptableOrUnknown(data['source_url']!, _sourceUrlMeta),
      );
    }
    if (data.containsKey('created_at_millis')) {
      context.handle(
        _createdAtMillisMeta,
        createdAtMillis.isAcceptableOrUnknown(
          data['created_at_millis']!,
          _createdAtMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_createdAtMillisMeta);
    }
    if (data.containsKey('updated_at_millis')) {
      context.handle(
        _updatedAtMillisMeta,
        updatedAtMillis.isAcceptableOrUnknown(
          data['updated_at_millis']!,
          _updatedAtMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMillisMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  UserPoem map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return UserPoem(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      poemKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}poem_key'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      authorNames: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}author_names'],
      )!,
      body: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}body'],
      )!,
      year: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}year'],
      ),
      language: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}language'],
      )!,
      contentHash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content_hash'],
      )!,
      sourceUrl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_url'],
      ),
      createdAtMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at_millis'],
      )!,
      updatedAtMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at_millis'],
      )!,
    );
  }

  @override
  $UserPoemsTable createAlias(String alias) {
    return $UserPoemsTable(attachedDatabase, alias);
  }
}

class UserPoem extends DataClass implements Insertable<UserPoem> {
  final int id;

  /// Stable unique identity prefixed with `user:` (e.g. `user:<32-hex>`).
  final String poemKey;

  /// Display title of the work.
  final String title;

  /// Comma-separated author names, empty when unspecified.
  final String authorNames;

  /// Full text body preserving line and stanza breaks.
  final String body;

  /// Optional publication or composition year.
  final String? year;

  /// Language code (`ru` or `en`).
  final String language;

  /// SHA-256 hex digest of normalized body text for duplicate detection.
  final String contentHash;

  /// Optional original URL when imported from the web.
  final String? sourceUrl;

  /// UTC epoch milliseconds when created.
  final int createdAtMillis;

  /// UTC epoch milliseconds when last updated.
  final int updatedAtMillis;
  const UserPoem({
    required this.id,
    required this.poemKey,
    required this.title,
    required this.authorNames,
    required this.body,
    this.year,
    required this.language,
    required this.contentHash,
    this.sourceUrl,
    required this.createdAtMillis,
    required this.updatedAtMillis,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['poem_key'] = Variable<String>(poemKey);
    map['title'] = Variable<String>(title);
    map['author_names'] = Variable<String>(authorNames);
    map['body'] = Variable<String>(body);
    if (!nullToAbsent || year != null) {
      map['year'] = Variable<String>(year);
    }
    map['language'] = Variable<String>(language);
    map['content_hash'] = Variable<String>(contentHash);
    if (!nullToAbsent || sourceUrl != null) {
      map['source_url'] = Variable<String>(sourceUrl);
    }
    map['created_at_millis'] = Variable<int>(createdAtMillis);
    map['updated_at_millis'] = Variable<int>(updatedAtMillis);
    return map;
  }

  UserPoemsCompanion toCompanion(bool nullToAbsent) {
    return UserPoemsCompanion(
      id: Value(id),
      poemKey: Value(poemKey),
      title: Value(title),
      authorNames: Value(authorNames),
      body: Value(body),
      year: year == null && nullToAbsent ? const Value.absent() : Value(year),
      language: Value(language),
      contentHash: Value(contentHash),
      sourceUrl: sourceUrl == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceUrl),
      createdAtMillis: Value(createdAtMillis),
      updatedAtMillis: Value(updatedAtMillis),
    );
  }

  factory UserPoem.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return UserPoem(
      id: serializer.fromJson<int>(json['id']),
      poemKey: serializer.fromJson<String>(json['poemKey']),
      title: serializer.fromJson<String>(json['title']),
      authorNames: serializer.fromJson<String>(json['authorNames']),
      body: serializer.fromJson<String>(json['body']),
      year: serializer.fromJson<String?>(json['year']),
      language: serializer.fromJson<String>(json['language']),
      contentHash: serializer.fromJson<String>(json['contentHash']),
      sourceUrl: serializer.fromJson<String?>(json['sourceUrl']),
      createdAtMillis: serializer.fromJson<int>(json['createdAtMillis']),
      updatedAtMillis: serializer.fromJson<int>(json['updatedAtMillis']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'poemKey': serializer.toJson<String>(poemKey),
      'title': serializer.toJson<String>(title),
      'authorNames': serializer.toJson<String>(authorNames),
      'body': serializer.toJson<String>(body),
      'year': serializer.toJson<String?>(year),
      'language': serializer.toJson<String>(language),
      'contentHash': serializer.toJson<String>(contentHash),
      'sourceUrl': serializer.toJson<String?>(sourceUrl),
      'createdAtMillis': serializer.toJson<int>(createdAtMillis),
      'updatedAtMillis': serializer.toJson<int>(updatedAtMillis),
    };
  }

  UserPoem copyWith({
    int? id,
    String? poemKey,
    String? title,
    String? authorNames,
    String? body,
    Value<String?> year = const Value.absent(),
    String? language,
    String? contentHash,
    Value<String?> sourceUrl = const Value.absent(),
    int? createdAtMillis,
    int? updatedAtMillis,
  }) => UserPoem(
    id: id ?? this.id,
    poemKey: poemKey ?? this.poemKey,
    title: title ?? this.title,
    authorNames: authorNames ?? this.authorNames,
    body: body ?? this.body,
    year: year.present ? year.value : this.year,
    language: language ?? this.language,
    contentHash: contentHash ?? this.contentHash,
    sourceUrl: sourceUrl.present ? sourceUrl.value : this.sourceUrl,
    createdAtMillis: createdAtMillis ?? this.createdAtMillis,
    updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
  );
  UserPoem copyWithCompanion(UserPoemsCompanion data) {
    return UserPoem(
      id: data.id.present ? data.id.value : this.id,
      poemKey: data.poemKey.present ? data.poemKey.value : this.poemKey,
      title: data.title.present ? data.title.value : this.title,
      authorNames: data.authorNames.present
          ? data.authorNames.value
          : this.authorNames,
      body: data.body.present ? data.body.value : this.body,
      year: data.year.present ? data.year.value : this.year,
      language: data.language.present ? data.language.value : this.language,
      contentHash: data.contentHash.present
          ? data.contentHash.value
          : this.contentHash,
      sourceUrl: data.sourceUrl.present ? data.sourceUrl.value : this.sourceUrl,
      createdAtMillis: data.createdAtMillis.present
          ? data.createdAtMillis.value
          : this.createdAtMillis,
      updatedAtMillis: data.updatedAtMillis.present
          ? data.updatedAtMillis.value
          : this.updatedAtMillis,
    );
  }

  @override
  String toString() {
    return (StringBuffer('UserPoem(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('title: $title, ')
          ..write('authorNames: $authorNames, ')
          ..write('body: $body, ')
          ..write('year: $year, ')
          ..write('language: $language, ')
          ..write('contentHash: $contentHash, ')
          ..write('sourceUrl: $sourceUrl, ')
          ..write('createdAtMillis: $createdAtMillis, ')
          ..write('updatedAtMillis: $updatedAtMillis')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    poemKey,
    title,
    authorNames,
    body,
    year,
    language,
    contentHash,
    sourceUrl,
    createdAtMillis,
    updatedAtMillis,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is UserPoem &&
          other.id == this.id &&
          other.poemKey == this.poemKey &&
          other.title == this.title &&
          other.authorNames == this.authorNames &&
          other.body == this.body &&
          other.year == this.year &&
          other.language == this.language &&
          other.contentHash == this.contentHash &&
          other.sourceUrl == this.sourceUrl &&
          other.createdAtMillis == this.createdAtMillis &&
          other.updatedAtMillis == this.updatedAtMillis);
}

class UserPoemsCompanion extends UpdateCompanion<UserPoem> {
  final Value<int> id;
  final Value<String> poemKey;
  final Value<String> title;
  final Value<String> authorNames;
  final Value<String> body;
  final Value<String?> year;
  final Value<String> language;
  final Value<String> contentHash;
  final Value<String?> sourceUrl;
  final Value<int> createdAtMillis;
  final Value<int> updatedAtMillis;
  const UserPoemsCompanion({
    this.id = const Value.absent(),
    this.poemKey = const Value.absent(),
    this.title = const Value.absent(),
    this.authorNames = const Value.absent(),
    this.body = const Value.absent(),
    this.year = const Value.absent(),
    this.language = const Value.absent(),
    this.contentHash = const Value.absent(),
    this.sourceUrl = const Value.absent(),
    this.createdAtMillis = const Value.absent(),
    this.updatedAtMillis = const Value.absent(),
  });
  UserPoemsCompanion.insert({
    this.id = const Value.absent(),
    required String poemKey,
    required String title,
    this.authorNames = const Value.absent(),
    required String body,
    this.year = const Value.absent(),
    required String language,
    required String contentHash,
    this.sourceUrl = const Value.absent(),
    required int createdAtMillis,
    required int updatedAtMillis,
  }) : poemKey = Value(poemKey),
       title = Value(title),
       body = Value(body),
       language = Value(language),
       contentHash = Value(contentHash),
       createdAtMillis = Value(createdAtMillis),
       updatedAtMillis = Value(updatedAtMillis);
  static Insertable<UserPoem> custom({
    Expression<int>? id,
    Expression<String>? poemKey,
    Expression<String>? title,
    Expression<String>? authorNames,
    Expression<String>? body,
    Expression<String>? year,
    Expression<String>? language,
    Expression<String>? contentHash,
    Expression<String>? sourceUrl,
    Expression<int>? createdAtMillis,
    Expression<int>? updatedAtMillis,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (poemKey != null) 'poem_key': poemKey,
      if (title != null) 'title': title,
      if (authorNames != null) 'author_names': authorNames,
      if (body != null) 'body': body,
      if (year != null) 'year': year,
      if (language != null) 'language': language,
      if (contentHash != null) 'content_hash': contentHash,
      if (sourceUrl != null) 'source_url': sourceUrl,
      if (createdAtMillis != null) 'created_at_millis': createdAtMillis,
      if (updatedAtMillis != null) 'updated_at_millis': updatedAtMillis,
    });
  }

  UserPoemsCompanion copyWith({
    Value<int>? id,
    Value<String>? poemKey,
    Value<String>? title,
    Value<String>? authorNames,
    Value<String>? body,
    Value<String?>? year,
    Value<String>? language,
    Value<String>? contentHash,
    Value<String?>? sourceUrl,
    Value<int>? createdAtMillis,
    Value<int>? updatedAtMillis,
  }) {
    return UserPoemsCompanion(
      id: id ?? this.id,
      poemKey: poemKey ?? this.poemKey,
      title: title ?? this.title,
      authorNames: authorNames ?? this.authorNames,
      body: body ?? this.body,
      year: year ?? this.year,
      language: language ?? this.language,
      contentHash: contentHash ?? this.contentHash,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      createdAtMillis: createdAtMillis ?? this.createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (poemKey.present) {
      map['poem_key'] = Variable<String>(poemKey.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (authorNames.present) {
      map['author_names'] = Variable<String>(authorNames.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (year.present) {
      map['year'] = Variable<String>(year.value);
    }
    if (language.present) {
      map['language'] = Variable<String>(language.value);
    }
    if (contentHash.present) {
      map['content_hash'] = Variable<String>(contentHash.value);
    }
    if (sourceUrl.present) {
      map['source_url'] = Variable<String>(sourceUrl.value);
    }
    if (createdAtMillis.present) {
      map['created_at_millis'] = Variable<int>(createdAtMillis.value);
    }
    if (updatedAtMillis.present) {
      map['updated_at_millis'] = Variable<int>(updatedAtMillis.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('UserPoemsCompanion(')
          ..write('id: $id, ')
          ..write('poemKey: $poemKey, ')
          ..write('title: $title, ')
          ..write('authorNames: $authorNames, ')
          ..write('body: $body, ')
          ..write('year: $year, ')
          ..write('language: $language, ')
          ..write('contentHash: $contentHash, ')
          ..write('sourceUrl: $sourceUrl, ')
          ..write('createdAtMillis: $createdAtMillis, ')
          ..write('updatedAtMillis: $updatedAtMillis')
          ..write(')'))
        .toString();
  }
}

class $UserPoemPassagesTable extends UserPoemPassages
    with TableInfo<$UserPoemPassagesTable, UserPoemPassage> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $UserPoemPassagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _userPoemIdMeta = const VerificationMeta(
    'userPoemId',
  );
  @override
  late final GeneratedColumn<int> userPoemId = GeneratedColumn<int>(
    'user_poem_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES user_poems (id)',
    ),
  );
  static const VerificationMeta _startTokenMeta = const VerificationMeta(
    'startToken',
  );
  @override
  late final GeneratedColumn<int> startToken = GeneratedColumn<int>(
    'start_token',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _endTokenMeta = const VerificationMeta(
    'endToken',
  );
  @override
  late final GeneratedColumn<int> endToken = GeneratedColumn<int>(
    'end_token',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _searchTextMeta = const VerificationMeta(
    'searchText',
  );
  @override
  late final GeneratedColumn<String> searchText = GeneratedColumn<String>(
    'search_text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    userPoemId,
    startToken,
    endToken,
    searchText,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'user_poem_passages';
  @override
  VerificationContext validateIntegrity(
    Insertable<UserPoemPassage> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('user_poem_id')) {
      context.handle(
        _userPoemIdMeta,
        userPoemId.isAcceptableOrUnknown(
          data['user_poem_id']!,
          _userPoemIdMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_userPoemIdMeta);
    }
    if (data.containsKey('start_token')) {
      context.handle(
        _startTokenMeta,
        startToken.isAcceptableOrUnknown(data['start_token']!, _startTokenMeta),
      );
    } else if (isInserting) {
      context.missing(_startTokenMeta);
    }
    if (data.containsKey('end_token')) {
      context.handle(
        _endTokenMeta,
        endToken.isAcceptableOrUnknown(data['end_token']!, _endTokenMeta),
      );
    } else if (isInserting) {
      context.missing(_endTokenMeta);
    }
    if (data.containsKey('search_text')) {
      context.handle(
        _searchTextMeta,
        searchText.isAcceptableOrUnknown(data['search_text']!, _searchTextMeta),
      );
    } else if (isInserting) {
      context.missing(_searchTextMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  UserPoemPassage map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return UserPoemPassage(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      userPoemId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}user_poem_id'],
      )!,
      startToken: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}start_token'],
      )!,
      endToken: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}end_token'],
      )!,
      searchText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}search_text'],
      )!,
    );
  }

  @override
  $UserPoemPassagesTable createAlias(String alias) {
    return $UserPoemPassagesTable(attachedDatabase, alias);
  }
}

class UserPoemPassage extends DataClass implements Insertable<UserPoemPassage> {
  final int id;
  final int userPoemId;
  final int startToken;
  final int endToken;
  final String searchText;
  const UserPoemPassage({
    required this.id,
    required this.userPoemId,
    required this.startToken,
    required this.endToken,
    required this.searchText,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['user_poem_id'] = Variable<int>(userPoemId);
    map['start_token'] = Variable<int>(startToken);
    map['end_token'] = Variable<int>(endToken);
    map['search_text'] = Variable<String>(searchText);
    return map;
  }

  UserPoemPassagesCompanion toCompanion(bool nullToAbsent) {
    return UserPoemPassagesCompanion(
      id: Value(id),
      userPoemId: Value(userPoemId),
      startToken: Value(startToken),
      endToken: Value(endToken),
      searchText: Value(searchText),
    );
  }

  factory UserPoemPassage.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return UserPoemPassage(
      id: serializer.fromJson<int>(json['id']),
      userPoemId: serializer.fromJson<int>(json['userPoemId']),
      startToken: serializer.fromJson<int>(json['startToken']),
      endToken: serializer.fromJson<int>(json['endToken']),
      searchText: serializer.fromJson<String>(json['searchText']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'userPoemId': serializer.toJson<int>(userPoemId),
      'startToken': serializer.toJson<int>(startToken),
      'endToken': serializer.toJson<int>(endToken),
      'searchText': serializer.toJson<String>(searchText),
    };
  }

  UserPoemPassage copyWith({
    int? id,
    int? userPoemId,
    int? startToken,
    int? endToken,
    String? searchText,
  }) => UserPoemPassage(
    id: id ?? this.id,
    userPoemId: userPoemId ?? this.userPoemId,
    startToken: startToken ?? this.startToken,
    endToken: endToken ?? this.endToken,
    searchText: searchText ?? this.searchText,
  );
  UserPoemPassage copyWithCompanion(UserPoemPassagesCompanion data) {
    return UserPoemPassage(
      id: data.id.present ? data.id.value : this.id,
      userPoemId: data.userPoemId.present
          ? data.userPoemId.value
          : this.userPoemId,
      startToken: data.startToken.present
          ? data.startToken.value
          : this.startToken,
      endToken: data.endToken.present ? data.endToken.value : this.endToken,
      searchText: data.searchText.present
          ? data.searchText.value
          : this.searchText,
    );
  }

  @override
  String toString() {
    return (StringBuffer('UserPoemPassage(')
          ..write('id: $id, ')
          ..write('userPoemId: $userPoemId, ')
          ..write('startToken: $startToken, ')
          ..write('endToken: $endToken, ')
          ..write('searchText: $searchText')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, userPoemId, startToken, endToken, searchText);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is UserPoemPassage &&
          other.id == this.id &&
          other.userPoemId == this.userPoemId &&
          other.startToken == this.startToken &&
          other.endToken == this.endToken &&
          other.searchText == this.searchText);
}

class UserPoemPassagesCompanion extends UpdateCompanion<UserPoemPassage> {
  final Value<int> id;
  final Value<int> userPoemId;
  final Value<int> startToken;
  final Value<int> endToken;
  final Value<String> searchText;
  const UserPoemPassagesCompanion({
    this.id = const Value.absent(),
    this.userPoemId = const Value.absent(),
    this.startToken = const Value.absent(),
    this.endToken = const Value.absent(),
    this.searchText = const Value.absent(),
  });
  UserPoemPassagesCompanion.insert({
    this.id = const Value.absent(),
    required int userPoemId,
    required int startToken,
    required int endToken,
    required String searchText,
  }) : userPoemId = Value(userPoemId),
       startToken = Value(startToken),
       endToken = Value(endToken),
       searchText = Value(searchText);
  static Insertable<UserPoemPassage> custom({
    Expression<int>? id,
    Expression<int>? userPoemId,
    Expression<int>? startToken,
    Expression<int>? endToken,
    Expression<String>? searchText,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (userPoemId != null) 'user_poem_id': userPoemId,
      if (startToken != null) 'start_token': startToken,
      if (endToken != null) 'end_token': endToken,
      if (searchText != null) 'search_text': searchText,
    });
  }

  UserPoemPassagesCompanion copyWith({
    Value<int>? id,
    Value<int>? userPoemId,
    Value<int>? startToken,
    Value<int>? endToken,
    Value<String>? searchText,
  }) {
    return UserPoemPassagesCompanion(
      id: id ?? this.id,
      userPoemId: userPoemId ?? this.userPoemId,
      startToken: startToken ?? this.startToken,
      endToken: endToken ?? this.endToken,
      searchText: searchText ?? this.searchText,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (userPoemId.present) {
      map['user_poem_id'] = Variable<int>(userPoemId.value);
    }
    if (startToken.present) {
      map['start_token'] = Variable<int>(startToken.value);
    }
    if (endToken.present) {
      map['end_token'] = Variable<int>(endToken.value);
    }
    if (searchText.present) {
      map['search_text'] = Variable<String>(searchText.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('UserPoemPassagesCompanion(')
          ..write('id: $id, ')
          ..write('userPoemId: $userPoemId, ')
          ..write('startToken: $startToken, ')
          ..write('endToken: $endToken, ')
          ..write('searchText: $searchText')
          ..write(')'))
        .toString();
  }
}

class $StudyChunkReviewLogsTable extends StudyChunkReviewLogs
    with TableInfo<$StudyChunkReviewLogsTable, StudyChunkReviewLog> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StudyChunkReviewLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _chunkIdMeta = const VerificationMeta(
    'chunkId',
  );
  @override
  late final GeneratedColumn<int> chunkId = GeneratedColumn<int>(
    'chunk_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _poemKeyMeta = const VerificationMeta(
    'poemKey',
  );
  @override
  late final GeneratedColumn<String> poemKey = GeneratedColumn<String>(
    'poem_key',
    aliasedName,
    false,
    additionalChecks: GeneratedColumn.checkTextLength(
      minTextLength: 1,
      maxTextLength: 256,
    ),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _ratingMeta = const VerificationMeta('rating');
  @override
  late final GeneratedColumn<int> rating = GeneratedColumn<int>(
    'rating',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _reviewMillisMeta = const VerificationMeta(
    'reviewMillis',
  );
  @override
  late final GeneratedColumn<int> reviewMillis = GeneratedColumn<int>(
    'review_millis',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _wasNewChunkMeta = const VerificationMeta(
    'wasNewChunk',
  );
  @override
  late final GeneratedColumn<bool> wasNewChunk = GeneratedColumn<bool>(
    'was_new_chunk',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("was_new_chunk" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    chunkId,
    poemKey,
    rating,
    reviewMillis,
    wasNewChunk,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'study_chunk_review_logs';
  @override
  VerificationContext validateIntegrity(
    Insertable<StudyChunkReviewLog> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('chunk_id')) {
      context.handle(
        _chunkIdMeta,
        chunkId.isAcceptableOrUnknown(data['chunk_id']!, _chunkIdMeta),
      );
    } else if (isInserting) {
      context.missing(_chunkIdMeta);
    }
    if (data.containsKey('poem_key')) {
      context.handle(
        _poemKeyMeta,
        poemKey.isAcceptableOrUnknown(data['poem_key']!, _poemKeyMeta),
      );
    } else if (isInserting) {
      context.missing(_poemKeyMeta);
    }
    if (data.containsKey('rating')) {
      context.handle(
        _ratingMeta,
        rating.isAcceptableOrUnknown(data['rating']!, _ratingMeta),
      );
    } else if (isInserting) {
      context.missing(_ratingMeta);
    }
    if (data.containsKey('review_millis')) {
      context.handle(
        _reviewMillisMeta,
        reviewMillis.isAcceptableOrUnknown(
          data['review_millis']!,
          _reviewMillisMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_reviewMillisMeta);
    }
    if (data.containsKey('was_new_chunk')) {
      context.handle(
        _wasNewChunkMeta,
        wasNewChunk.isAcceptableOrUnknown(
          data['was_new_chunk']!,
          _wasNewChunkMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  StudyChunkReviewLog map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StudyChunkReviewLog(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      chunkId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}chunk_id'],
      )!,
      poemKey: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}poem_key'],
      )!,
      rating: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}rating'],
      )!,
      reviewMillis: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}review_millis'],
      )!,
      wasNewChunk: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}was_new_chunk'],
      )!,
    );
  }

  @override
  $StudyChunkReviewLogsTable createAlias(String alias) {
    return $StudyChunkReviewLogsTable(attachedDatabase, alias);
  }
}

class StudyChunkReviewLog extends DataClass
    implements Insertable<StudyChunkReviewLog> {
  final int id;
  final int chunkId;
  final String poemKey;
  final int rating;
  final int reviewMillis;
  final bool wasNewChunk;
  const StudyChunkReviewLog({
    required this.id,
    required this.chunkId,
    required this.poemKey,
    required this.rating,
    required this.reviewMillis,
    required this.wasNewChunk,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['chunk_id'] = Variable<int>(chunkId);
    map['poem_key'] = Variable<String>(poemKey);
    map['rating'] = Variable<int>(rating);
    map['review_millis'] = Variable<int>(reviewMillis);
    map['was_new_chunk'] = Variable<bool>(wasNewChunk);
    return map;
  }

  StudyChunkReviewLogsCompanion toCompanion(bool nullToAbsent) {
    return StudyChunkReviewLogsCompanion(
      id: Value(id),
      chunkId: Value(chunkId),
      poemKey: Value(poemKey),
      rating: Value(rating),
      reviewMillis: Value(reviewMillis),
      wasNewChunk: Value(wasNewChunk),
    );
  }

  factory StudyChunkReviewLog.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StudyChunkReviewLog(
      id: serializer.fromJson<int>(json['id']),
      chunkId: serializer.fromJson<int>(json['chunkId']),
      poemKey: serializer.fromJson<String>(json['poemKey']),
      rating: serializer.fromJson<int>(json['rating']),
      reviewMillis: serializer.fromJson<int>(json['reviewMillis']),
      wasNewChunk: serializer.fromJson<bool>(json['wasNewChunk']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'chunkId': serializer.toJson<int>(chunkId),
      'poemKey': serializer.toJson<String>(poemKey),
      'rating': serializer.toJson<int>(rating),
      'reviewMillis': serializer.toJson<int>(reviewMillis),
      'wasNewChunk': serializer.toJson<bool>(wasNewChunk),
    };
  }

  StudyChunkReviewLog copyWith({
    int? id,
    int? chunkId,
    String? poemKey,
    int? rating,
    int? reviewMillis,
    bool? wasNewChunk,
  }) => StudyChunkReviewLog(
    id: id ?? this.id,
    chunkId: chunkId ?? this.chunkId,
    poemKey: poemKey ?? this.poemKey,
    rating: rating ?? this.rating,
    reviewMillis: reviewMillis ?? this.reviewMillis,
    wasNewChunk: wasNewChunk ?? this.wasNewChunk,
  );
  StudyChunkReviewLog copyWithCompanion(StudyChunkReviewLogsCompanion data) {
    return StudyChunkReviewLog(
      id: data.id.present ? data.id.value : this.id,
      chunkId: data.chunkId.present ? data.chunkId.value : this.chunkId,
      poemKey: data.poemKey.present ? data.poemKey.value : this.poemKey,
      rating: data.rating.present ? data.rating.value : this.rating,
      reviewMillis: data.reviewMillis.present
          ? data.reviewMillis.value
          : this.reviewMillis,
      wasNewChunk: data.wasNewChunk.present
          ? data.wasNewChunk.value
          : this.wasNewChunk,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StudyChunkReviewLog(')
          ..write('id: $id, ')
          ..write('chunkId: $chunkId, ')
          ..write('poemKey: $poemKey, ')
          ..write('rating: $rating, ')
          ..write('reviewMillis: $reviewMillis, ')
          ..write('wasNewChunk: $wasNewChunk')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, chunkId, poemKey, rating, reviewMillis, wasNewChunk);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StudyChunkReviewLog &&
          other.id == this.id &&
          other.chunkId == this.chunkId &&
          other.poemKey == this.poemKey &&
          other.rating == this.rating &&
          other.reviewMillis == this.reviewMillis &&
          other.wasNewChunk == this.wasNewChunk);
}

class StudyChunkReviewLogsCompanion
    extends UpdateCompanion<StudyChunkReviewLog> {
  final Value<int> id;
  final Value<int> chunkId;
  final Value<String> poemKey;
  final Value<int> rating;
  final Value<int> reviewMillis;
  final Value<bool> wasNewChunk;
  const StudyChunkReviewLogsCompanion({
    this.id = const Value.absent(),
    this.chunkId = const Value.absent(),
    this.poemKey = const Value.absent(),
    this.rating = const Value.absent(),
    this.reviewMillis = const Value.absent(),
    this.wasNewChunk = const Value.absent(),
  });
  StudyChunkReviewLogsCompanion.insert({
    this.id = const Value.absent(),
    required int chunkId,
    required String poemKey,
    required int rating,
    required int reviewMillis,
    this.wasNewChunk = const Value.absent(),
  }) : chunkId = Value(chunkId),
       poemKey = Value(poemKey),
       rating = Value(rating),
       reviewMillis = Value(reviewMillis);
  static Insertable<StudyChunkReviewLog> custom({
    Expression<int>? id,
    Expression<int>? chunkId,
    Expression<String>? poemKey,
    Expression<int>? rating,
    Expression<int>? reviewMillis,
    Expression<bool>? wasNewChunk,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (chunkId != null) 'chunk_id': chunkId,
      if (poemKey != null) 'poem_key': poemKey,
      if (rating != null) 'rating': rating,
      if (reviewMillis != null) 'review_millis': reviewMillis,
      if (wasNewChunk != null) 'was_new_chunk': wasNewChunk,
    });
  }

  StudyChunkReviewLogsCompanion copyWith({
    Value<int>? id,
    Value<int>? chunkId,
    Value<String>? poemKey,
    Value<int>? rating,
    Value<int>? reviewMillis,
    Value<bool>? wasNewChunk,
  }) {
    return StudyChunkReviewLogsCompanion(
      id: id ?? this.id,
      chunkId: chunkId ?? this.chunkId,
      poemKey: poemKey ?? this.poemKey,
      rating: rating ?? this.rating,
      reviewMillis: reviewMillis ?? this.reviewMillis,
      wasNewChunk: wasNewChunk ?? this.wasNewChunk,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (chunkId.present) {
      map['chunk_id'] = Variable<int>(chunkId.value);
    }
    if (poemKey.present) {
      map['poem_key'] = Variable<String>(poemKey.value);
    }
    if (rating.present) {
      map['rating'] = Variable<int>(rating.value);
    }
    if (reviewMillis.present) {
      map['review_millis'] = Variable<int>(reviewMillis.value);
    }
    if (wasNewChunk.present) {
      map['was_new_chunk'] = Variable<bool>(wasNewChunk.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StudyChunkReviewLogsCompanion(')
          ..write('id: $id, ')
          ..write('chunkId: $chunkId, ')
          ..write('poemKey: $poemKey, ')
          ..write('rating: $rating, ')
          ..write('reviewMillis: $reviewMillis, ')
          ..write('wasNewChunk: $wasNewChunk')
          ..write(')'))
        .toString();
  }
}

abstract class _$StudyDatabase extends GeneratedDatabase {
  _$StudyDatabase(QueryExecutor e) : super(e);
  $StudyDatabaseManager get managers => $StudyDatabaseManager(this);
  late final $StudyCardsTable studyCards = $StudyCardsTable(this);
  late final $StudyReviewLogsTable studyReviewLogs = $StudyReviewLogsTable(
    this,
  );
  late final $StudyChunksTable studyChunks = $StudyChunksTable(this);
  late final $RecentPoemsTable recentPoems = $RecentPoemsTable(this);
  late final $UserPoemsTable userPoems = $UserPoemsTable(this);
  late final $UserPoemPassagesTable userPoemPassages = $UserPoemPassagesTable(
    this,
  );
  late final $StudyChunkReviewLogsTable studyChunkReviewLogs =
      $StudyChunkReviewLogsTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    studyCards,
    studyReviewLogs,
    studyChunks,
    recentPoems,
    userPoems,
    userPoemPassages,
    studyChunkReviewLogs,
  ];
}

typedef $$StudyCardsTableCreateCompanionBuilder = StudyCardsCompanion Function({
  Value<int> id,
  required String poemKey,
  required int state,
  Value<int?> step,
  Value<double?> stability,
  Value<double?> difficulty,
  required int dueMillis,
  Value<int?> lastReviewMillis,
});
typedef $$StudyCardsTableUpdateCompanionBuilder = StudyCardsCompanion Function({
  Value<int> id,
  Value<String> poemKey,
  Value<int> state,
  Value<int?> step,
  Value<double?> stability,
  Value<double?> difficulty,
  Value<int> dueMillis,
  Value<int?> lastReviewMillis,
});

final class $$StudyCardsTableReferences
    extends BaseReferences<_$StudyDatabase, $StudyCardsTable, StudyCard> {
  $$StudyCardsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static MultiTypedResultKey<$StudyReviewLogsTable, List<StudyReviewLog>>
  _studyReviewLogsRefsTable(_$StudyDatabase db) =>
      MultiTypedResultKey.fromTable(
        db.studyReviewLogs,
        aliasName: 'study_cards__id__study_review_logs__card_id',
      );

  $$StudyReviewLogsTableProcessedTableManager get studyReviewLogsRefs {
    final manager = $$StudyReviewLogsTableTableManager(
      $_db,
      $_db.studyReviewLogs,
    ).filter((f) => f.cardId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(
      _studyReviewLogsRefsTable($_db),
    );
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$StudyCardsTableFilterComposer
    extends Composer<_$StudyDatabase, $StudyCardsTable> {
  $$StudyCardsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get step => $composableBuilder(
    column: $table.step,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get stability => $composableBuilder(
    column: $table.stability,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get dueMillis => $composableBuilder(
    column: $table.dueMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => ColumnFilters(column),
  );

  Expression<bool> studyReviewLogsRefs(
    Expression<bool> Function($$StudyReviewLogsTableFilterComposer f) f,
  ) {
    final $$StudyReviewLogsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.studyReviewLogs,
      getReferencedColumn: (t) => t.cardId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$StudyReviewLogsTableFilterComposer(
            $db: $db,
            $table: $db.studyReviewLogs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$StudyCardsTableOrderingComposer
    extends Composer<_$StudyDatabase, $StudyCardsTable> {
  $$StudyCardsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get step => $composableBuilder(
    column: $table.step,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get stability => $composableBuilder(
    column: $table.stability,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get dueMillis => $composableBuilder(
    column: $table.dueMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$StudyCardsTableAnnotationComposer
    extends Composer<_$StudyDatabase, $StudyCardsTable> {
  $$StudyCardsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get poemKey =>
      $composableBuilder(column: $table.poemKey, builder: (column) => column);

  GeneratedColumn<int> get state =>
      $composableBuilder(column: $table.state, builder: (column) => column);

  GeneratedColumn<int> get step =>
      $composableBuilder(column: $table.step, builder: (column) => column);

  GeneratedColumn<double> get stability =>
      $composableBuilder(column: $table.stability, builder: (column) => column);

  GeneratedColumn<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => column,
  );

  GeneratedColumn<int> get dueMillis =>
      $composableBuilder(column: $table.dueMillis, builder: (column) => column);

  GeneratedColumn<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => column,
  );

  Expression<T> studyReviewLogsRefs<T extends Object>(
    Expression<T> Function($$StudyReviewLogsTableAnnotationComposer a) f,
  ) {
    final $$StudyReviewLogsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.studyReviewLogs,
      getReferencedColumn: (t) => t.cardId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$StudyReviewLogsTableAnnotationComposer(
            $db: $db,
            $table: $db.studyReviewLogs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$StudyCardsTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $StudyCardsTable,
          StudyCard,
          $$StudyCardsTableFilterComposer,
          $$StudyCardsTableOrderingComposer,
          $$StudyCardsTableAnnotationComposer,
          $$StudyCardsTableCreateCompanionBuilder,
          $$StudyCardsTableUpdateCompanionBuilder,
          (StudyCard, $$StudyCardsTableReferences),
          StudyCard,
          PrefetchHooks Function({bool studyReviewLogsRefs})
        > {
  $$StudyCardsTableTableManager(_$StudyDatabase db, $StudyCardsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StudyCardsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StudyCardsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$StudyCardsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> poemKey = const Value.absent(),
                Value<int> state = const Value.absent(),
                Value<int?> step = const Value.absent(),
                Value<double?> stability = const Value.absent(),
                Value<double?> difficulty = const Value.absent(),
                Value<int> dueMillis = const Value.absent(),
                Value<int?> lastReviewMillis = const Value.absent(),
              }) => StudyCardsCompanion(
                id: id,
                poemKey: poemKey,
                state: state,
                step: step,
                stability: stability,
                difficulty: difficulty,
                dueMillis: dueMillis,
                lastReviewMillis: lastReviewMillis,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String poemKey,
                required int state,
                Value<int?> step = const Value.absent(),
                Value<double?> stability = const Value.absent(),
                Value<double?> difficulty = const Value.absent(),
                required int dueMillis,
                Value<int?> lastReviewMillis = const Value.absent(),
              }) => StudyCardsCompanion.insert(
                id: id,
                poemKey: poemKey,
                state: state,
                step: step,
                stability: stability,
                difficulty: difficulty,
                dueMillis: dueMillis,
                lastReviewMillis: lastReviewMillis,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$StudyCardsTable, StudyCard>(table),
                  $$StudyCardsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({studyReviewLogsRefs = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [
                if (studyReviewLogsRefs) db.studyReviewLogs,
              ],
              addJoins: null,
              getPrefetchedDataCallback: (items) async {
                return [
                  if (studyReviewLogsRefs)
                    await $_getPrefetchedDataByColumns<
                      StudyCard,
                      $StudyCardsTable,
                      StudyReviewLog,
                      $StudyReviewLogsTable
                    >(
                      currentTable: table,
                      referencedTable: $$StudyCardsTableReferences
                          ._studyReviewLogsRefsTable(db),
                      managerFromTypedResult: (p0) =>
                          $$StudyCardsTableReferences(
                            db,
                            table,
                            p0,
                          ).studyReviewLogsRefs,
                      currentColumn: 'id',
                      referencedColumn: 'card_id',
                      typedResults: items,
                    ),
                ];
              },
            );
          },
        ),
      );
}

typedef $$StudyCardsTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $StudyCardsTable,
      StudyCard,
      $$StudyCardsTableFilterComposer,
      $$StudyCardsTableOrderingComposer,
      $$StudyCardsTableAnnotationComposer,
      $$StudyCardsTableCreateCompanionBuilder,
      $$StudyCardsTableUpdateCompanionBuilder,
      (StudyCard, $$StudyCardsTableReferences),
      StudyCard,
      PrefetchHooks Function({bool studyReviewLogsRefs})
    >;
typedef $$StudyReviewLogsTableCreateCompanionBuilder =
    StudyReviewLogsCompanion Function({
      Value<int> id,
      required int cardId,
      required int rating,
      required int reviewMillis,
      Value<int?> reviewDurationMillis,
    });
typedef $$StudyReviewLogsTableUpdateCompanionBuilder =
    StudyReviewLogsCompanion Function({
      Value<int> id,
      Value<int> cardId,
      Value<int> rating,
      Value<int> reviewMillis,
      Value<int?> reviewDurationMillis,
    });

final class $$StudyReviewLogsTableReferences
    extends
        BaseReferences<_$StudyDatabase, $StudyReviewLogsTable, StudyReviewLog> {
  $$StudyReviewLogsTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $StudyCardsTable _cardIdTable(_$StudyDatabase db) =>
      db.studyCards.createAlias('study_review_logs__card_id__study_cards__id');

  $$StudyCardsTableProcessedTableManager get cardId {
    final $_column = $_itemColumn<int>('card_id')!;

    final manager = $$StudyCardsTableTableManager(
      $_db,
      $_db.studyCards,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_cardIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$StudyReviewLogsTableFilterComposer
    extends Composer<_$StudyDatabase, $StudyReviewLogsTable> {
  $$StudyReviewLogsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get rating => $composableBuilder(
    column: $table.rating,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get reviewDurationMillis => $composableBuilder(
    column: $table.reviewDurationMillis,
    builder: (column) => ColumnFilters(column),
  );

  $$StudyCardsTableFilterComposer get cardId {
    final $$StudyCardsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.cardId,
      referencedTable: $db.studyCards,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$StudyCardsTableFilterComposer(
            $db: $db,
            $table: $db.studyCards,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$StudyReviewLogsTableOrderingComposer
    extends Composer<_$StudyDatabase, $StudyReviewLogsTable> {
  $$StudyReviewLogsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get rating => $composableBuilder(
    column: $table.rating,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get reviewDurationMillis => $composableBuilder(
    column: $table.reviewDurationMillis,
    builder: (column) => ColumnOrderings(column),
  );

  $$StudyCardsTableOrderingComposer get cardId {
    final $$StudyCardsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.cardId,
      referencedTable: $db.studyCards,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$StudyCardsTableOrderingComposer(
            $db: $db,
            $table: $db.studyCards,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$StudyReviewLogsTableAnnotationComposer
    extends Composer<_$StudyDatabase, $StudyReviewLogsTable> {
  $$StudyReviewLogsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get rating =>
      $composableBuilder(column: $table.rating, builder: (column) => column);

  GeneratedColumn<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => column,
  );

  GeneratedColumn<int> get reviewDurationMillis => $composableBuilder(
    column: $table.reviewDurationMillis,
    builder: (column) => column,
  );

  $$StudyCardsTableAnnotationComposer get cardId {
    final $$StudyCardsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.cardId,
      referencedTable: $db.studyCards,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$StudyCardsTableAnnotationComposer(
            $db: $db,
            $table: $db.studyCards,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$StudyReviewLogsTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $StudyReviewLogsTable,
          StudyReviewLog,
          $$StudyReviewLogsTableFilterComposer,
          $$StudyReviewLogsTableOrderingComposer,
          $$StudyReviewLogsTableAnnotationComposer,
          $$StudyReviewLogsTableCreateCompanionBuilder,
          $$StudyReviewLogsTableUpdateCompanionBuilder,
          (StudyReviewLog, $$StudyReviewLogsTableReferences),
          StudyReviewLog,
          PrefetchHooks Function({bool cardId})
        > {
  $$StudyReviewLogsTableTableManager(
    _$StudyDatabase db,
    $StudyReviewLogsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StudyReviewLogsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StudyReviewLogsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$StudyReviewLogsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> cardId = const Value.absent(),
                Value<int> rating = const Value.absent(),
                Value<int> reviewMillis = const Value.absent(),
                Value<int?> reviewDurationMillis = const Value.absent(),
              }) => StudyReviewLogsCompanion(
                id: id,
                cardId: cardId,
                rating: rating,
                reviewMillis: reviewMillis,
                reviewDurationMillis: reviewDurationMillis,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int cardId,
                required int rating,
                required int reviewMillis,
                Value<int?> reviewDurationMillis = const Value.absent(),
              }) => StudyReviewLogsCompanion.insert(
                id: id,
                cardId: cardId,
                rating: rating,
                reviewMillis: reviewMillis,
                reviewDurationMillis: reviewDurationMillis,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$StudyReviewLogsTable, StudyReviewLog>(table),
                  $$StudyReviewLogsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({cardId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (cardId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.cardId,
                        referencedTable: $$StudyReviewLogsTableReferences
                            ._cardIdTable(db),
                        referencedColumn: $$StudyReviewLogsTableReferences
                            ._cardIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$StudyReviewLogsTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $StudyReviewLogsTable,
      StudyReviewLog,
      $$StudyReviewLogsTableFilterComposer,
      $$StudyReviewLogsTableOrderingComposer,
      $$StudyReviewLogsTableAnnotationComposer,
      $$StudyReviewLogsTableCreateCompanionBuilder,
      $$StudyReviewLogsTableUpdateCompanionBuilder,
      (StudyReviewLog, $$StudyReviewLogsTableReferences),
      StudyReviewLog,
      PrefetchHooks Function({bool cardId})
    >;
typedef $$StudyChunksTableCreateCompanionBuilder =
    StudyChunksCompanion Function({
      Value<int> id,
      required String poemKey,
      required int chunkIndex,
      required int startToken,
      required int endToken,
      required int startLine,
      required int endLine,
      required String excerpt,
      required String status,
      Value<int> wrongWordsCount,
      required int totalWordsCount,
      Value<double> lastScore,
      Value<String?> lastMistakesJson,
      required int state,
      Value<int?> step,
      Value<double?> stability,
      Value<double?> difficulty,
      required int dueMillis,
      Value<int?> lastReviewMillis,
      required int updatedAtMillis,
    });
typedef $$StudyChunksTableUpdateCompanionBuilder =
    StudyChunksCompanion Function({
      Value<int> id,
      Value<String> poemKey,
      Value<int> chunkIndex,
      Value<int> startToken,
      Value<int> endToken,
      Value<int> startLine,
      Value<int> endLine,
      Value<String> excerpt,
      Value<String> status,
      Value<int> wrongWordsCount,
      Value<int> totalWordsCount,
      Value<double> lastScore,
      Value<String?> lastMistakesJson,
      Value<int> state,
      Value<int?> step,
      Value<double?> stability,
      Value<double?> difficulty,
      Value<int> dueMillis,
      Value<int?> lastReviewMillis,
      Value<int> updatedAtMillis,
    });

class $$StudyChunksTableFilterComposer
    extends Composer<_$StudyDatabase, $StudyChunksTable> {
  $$StudyChunksTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get chunkIndex => $composableBuilder(
    column: $table.chunkIndex,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get endToken => $composableBuilder(
    column: $table.endToken,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get startLine => $composableBuilder(
    column: $table.startLine,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get endLine => $composableBuilder(
    column: $table.endLine,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get excerpt => $composableBuilder(
    column: $table.excerpt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get wrongWordsCount => $composableBuilder(
    column: $table.wrongWordsCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get totalWordsCount => $composableBuilder(
    column: $table.totalWordsCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get lastScore => $composableBuilder(
    column: $table.lastScore,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastMistakesJson => $composableBuilder(
    column: $table.lastMistakesJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get step => $composableBuilder(
    column: $table.step,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get stability => $composableBuilder(
    column: $table.stability,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get dueMillis => $composableBuilder(
    column: $table.dueMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => ColumnFilters(column),
  );
}

class $$StudyChunksTableOrderingComposer
    extends Composer<_$StudyDatabase, $StudyChunksTable> {
  $$StudyChunksTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get chunkIndex => $composableBuilder(
    column: $table.chunkIndex,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get endToken => $composableBuilder(
    column: $table.endToken,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get startLine => $composableBuilder(
    column: $table.startLine,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get endLine => $composableBuilder(
    column: $table.endLine,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get excerpt => $composableBuilder(
    column: $table.excerpt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get wrongWordsCount => $composableBuilder(
    column: $table.wrongWordsCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get totalWordsCount => $composableBuilder(
    column: $table.totalWordsCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get lastScore => $composableBuilder(
    column: $table.lastScore,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastMistakesJson => $composableBuilder(
    column: $table.lastMistakesJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get state => $composableBuilder(
    column: $table.state,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get step => $composableBuilder(
    column: $table.step,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get stability => $composableBuilder(
    column: $table.stability,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get dueMillis => $composableBuilder(
    column: $table.dueMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$StudyChunksTableAnnotationComposer
    extends Composer<_$StudyDatabase, $StudyChunksTable> {
  $$StudyChunksTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get poemKey =>
      $composableBuilder(column: $table.poemKey, builder: (column) => column);

  GeneratedColumn<int> get chunkIndex => $composableBuilder(
    column: $table.chunkIndex,
    builder: (column) => column,
  );

  GeneratedColumn<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => column,
  );

  GeneratedColumn<int> get endToken =>
      $composableBuilder(column: $table.endToken, builder: (column) => column);

  GeneratedColumn<int> get startLine =>
      $composableBuilder(column: $table.startLine, builder: (column) => column);

  GeneratedColumn<int> get endLine =>
      $composableBuilder(column: $table.endLine, builder: (column) => column);

  GeneratedColumn<String> get excerpt =>
      $composableBuilder(column: $table.excerpt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<int> get wrongWordsCount => $composableBuilder(
    column: $table.wrongWordsCount,
    builder: (column) => column,
  );

  GeneratedColumn<int> get totalWordsCount => $composableBuilder(
    column: $table.totalWordsCount,
    builder: (column) => column,
  );

  GeneratedColumn<double> get lastScore =>
      $composableBuilder(column: $table.lastScore, builder: (column) => column);

  GeneratedColumn<String> get lastMistakesJson => $composableBuilder(
    column: $table.lastMistakesJson,
    builder: (column) => column,
  );

  GeneratedColumn<int> get state =>
      $composableBuilder(column: $table.state, builder: (column) => column);

  GeneratedColumn<int> get step =>
      $composableBuilder(column: $table.step, builder: (column) => column);

  GeneratedColumn<double> get stability =>
      $composableBuilder(column: $table.stability, builder: (column) => column);

  GeneratedColumn<double> get difficulty => $composableBuilder(
    column: $table.difficulty,
    builder: (column) => column,
  );

  GeneratedColumn<int> get dueMillis =>
      $composableBuilder(column: $table.dueMillis, builder: (column) => column);

  GeneratedColumn<int> get lastReviewMillis => $composableBuilder(
    column: $table.lastReviewMillis,
    builder: (column) => column,
  );

  GeneratedColumn<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => column,
  );
}

class $$StudyChunksTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $StudyChunksTable,
          StudyChunk,
          $$StudyChunksTableFilterComposer,
          $$StudyChunksTableOrderingComposer,
          $$StudyChunksTableAnnotationComposer,
          $$StudyChunksTableCreateCompanionBuilder,
          $$StudyChunksTableUpdateCompanionBuilder,
          (
            StudyChunk,
            BaseReferences<_$StudyDatabase, $StudyChunksTable, StudyChunk>,
          ),
          StudyChunk,
          PrefetchHooks Function()
        > {
  $$StudyChunksTableTableManager(_$StudyDatabase db, $StudyChunksTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StudyChunksTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StudyChunksTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$StudyChunksTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> poemKey = const Value.absent(),
                Value<int> chunkIndex = const Value.absent(),
                Value<int> startToken = const Value.absent(),
                Value<int> endToken = const Value.absent(),
                Value<int> startLine = const Value.absent(),
                Value<int> endLine = const Value.absent(),
                Value<String> excerpt = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<int> wrongWordsCount = const Value.absent(),
                Value<int> totalWordsCount = const Value.absent(),
                Value<double> lastScore = const Value.absent(),
                Value<String?> lastMistakesJson = const Value.absent(),
                Value<int> state = const Value.absent(),
                Value<int?> step = const Value.absent(),
                Value<double?> stability = const Value.absent(),
                Value<double?> difficulty = const Value.absent(),
                Value<int> dueMillis = const Value.absent(),
                Value<int?> lastReviewMillis = const Value.absent(),
                Value<int> updatedAtMillis = const Value.absent(),
              }) => StudyChunksCompanion(
                id: id,
                poemKey: poemKey,
                chunkIndex: chunkIndex,
                startToken: startToken,
                endToken: endToken,
                startLine: startLine,
                endLine: endLine,
                excerpt: excerpt,
                status: status,
                wrongWordsCount: wrongWordsCount,
                totalWordsCount: totalWordsCount,
                lastScore: lastScore,
                lastMistakesJson: lastMistakesJson,
                state: state,
                step: step,
                stability: stability,
                difficulty: difficulty,
                dueMillis: dueMillis,
                lastReviewMillis: lastReviewMillis,
                updatedAtMillis: updatedAtMillis,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String poemKey,
                required int chunkIndex,
                required int startToken,
                required int endToken,
                required int startLine,
                required int endLine,
                required String excerpt,
                required String status,
                Value<int> wrongWordsCount = const Value.absent(),
                required int totalWordsCount,
                Value<double> lastScore = const Value.absent(),
                Value<String?> lastMistakesJson = const Value.absent(),
                required int state,
                Value<int?> step = const Value.absent(),
                Value<double?> stability = const Value.absent(),
                Value<double?> difficulty = const Value.absent(),
                required int dueMillis,
                Value<int?> lastReviewMillis = const Value.absent(),
                required int updatedAtMillis,
              }) => StudyChunksCompanion.insert(
                id: id,
                poemKey: poemKey,
                chunkIndex: chunkIndex,
                startToken: startToken,
                endToken: endToken,
                startLine: startLine,
                endLine: endLine,
                excerpt: excerpt,
                status: status,
                wrongWordsCount: wrongWordsCount,
                totalWordsCount: totalWordsCount,
                lastScore: lastScore,
                lastMistakesJson: lastMistakesJson,
                state: state,
                step: step,
                stability: stability,
                difficulty: difficulty,
                dueMillis: dueMillis,
                lastReviewMillis: lastReviewMillis,
                updatedAtMillis: updatedAtMillis,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$StudyChunksTable, StudyChunk>(table),
                  BaseReferences<
                    _$StudyDatabase,
                    $StudyChunksTable,
                    StudyChunk
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$StudyChunksTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $StudyChunksTable,
      StudyChunk,
      $$StudyChunksTableFilterComposer,
      $$StudyChunksTableOrderingComposer,
      $$StudyChunksTableAnnotationComposer,
      $$StudyChunksTableCreateCompanionBuilder,
      $$StudyChunksTableUpdateCompanionBuilder,
      (
        StudyChunk,
        BaseReferences<_$StudyDatabase, $StudyChunksTable, StudyChunk>,
      ),
      StudyChunk,
      PrefetchHooks Function()
    >;
typedef $$RecentPoemsTableCreateCompanionBuilder =
    RecentPoemsCompanion Function({
      required String poemKey,
      required int poemId,
      required String title,
      required String authorNames,
      required String language,
      required int lastOpenedMillis,
      Value<int> rowid,
    });
typedef $$RecentPoemsTableUpdateCompanionBuilder =
    RecentPoemsCompanion Function({
      Value<String> poemKey,
      Value<int> poemId,
      Value<String> title,
      Value<String> authorNames,
      Value<String> language,
      Value<int> lastOpenedMillis,
      Value<int> rowid,
    });

class $$RecentPoemsTableFilterComposer
    extends Composer<_$StudyDatabase, $RecentPoemsTable> {
  $$RecentPoemsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get poemId => $composableBuilder(
    column: $table.poemId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastOpenedMillis => $composableBuilder(
    column: $table.lastOpenedMillis,
    builder: (column) => ColumnFilters(column),
  );
}

class $$RecentPoemsTableOrderingComposer
    extends Composer<_$StudyDatabase, $RecentPoemsTable> {
  $$RecentPoemsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get poemId => $composableBuilder(
    column: $table.poemId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastOpenedMillis => $composableBuilder(
    column: $table.lastOpenedMillis,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$RecentPoemsTableAnnotationComposer
    extends Composer<_$StudyDatabase, $RecentPoemsTable> {
  $$RecentPoemsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get poemKey =>
      $composableBuilder(column: $table.poemKey, builder: (column) => column);

  GeneratedColumn<int> get poemId =>
      $composableBuilder(column: $table.poemId, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => column,
  );

  GeneratedColumn<String> get language =>
      $composableBuilder(column: $table.language, builder: (column) => column);

  GeneratedColumn<int> get lastOpenedMillis => $composableBuilder(
    column: $table.lastOpenedMillis,
    builder: (column) => column,
  );
}

class $$RecentPoemsTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $RecentPoemsTable,
          RecentPoem,
          $$RecentPoemsTableFilterComposer,
          $$RecentPoemsTableOrderingComposer,
          $$RecentPoemsTableAnnotationComposer,
          $$RecentPoemsTableCreateCompanionBuilder,
          $$RecentPoemsTableUpdateCompanionBuilder,
          (
            RecentPoem,
            BaseReferences<_$StudyDatabase, $RecentPoemsTable, RecentPoem>,
          ),
          RecentPoem,
          PrefetchHooks Function()
        > {
  $$RecentPoemsTableTableManager(_$StudyDatabase db, $RecentPoemsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$RecentPoemsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$RecentPoemsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$RecentPoemsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> poemKey = const Value.absent(),
                Value<int> poemId = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> authorNames = const Value.absent(),
                Value<String> language = const Value.absent(),
                Value<int> lastOpenedMillis = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => RecentPoemsCompanion(
                poemKey: poemKey,
                poemId: poemId,
                title: title,
                authorNames: authorNames,
                language: language,
                lastOpenedMillis: lastOpenedMillis,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String poemKey,
                required int poemId,
                required String title,
                required String authorNames,
                required String language,
                required int lastOpenedMillis,
                Value<int> rowid = const Value.absent(),
              }) => RecentPoemsCompanion.insert(
                poemKey: poemKey,
                poemId: poemId,
                title: title,
                authorNames: authorNames,
                language: language,
                lastOpenedMillis: lastOpenedMillis,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$RecentPoemsTable, RecentPoem>(table),
                  BaseReferences<
                    _$StudyDatabase,
                    $RecentPoemsTable,
                    RecentPoem
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$RecentPoemsTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $RecentPoemsTable,
      RecentPoem,
      $$RecentPoemsTableFilterComposer,
      $$RecentPoemsTableOrderingComposer,
      $$RecentPoemsTableAnnotationComposer,
      $$RecentPoemsTableCreateCompanionBuilder,
      $$RecentPoemsTableUpdateCompanionBuilder,
      (
        RecentPoem,
        BaseReferences<_$StudyDatabase, $RecentPoemsTable, RecentPoem>,
      ),
      RecentPoem,
      PrefetchHooks Function()
    >;
typedef $$UserPoemsTableCreateCompanionBuilder = UserPoemsCompanion Function({
  Value<int> id,
  required String poemKey,
  required String title,
  Value<String> authorNames,
  required String body,
  Value<String?> year,
  required String language,
  required String contentHash,
  Value<String?> sourceUrl,
  required int createdAtMillis,
  required int updatedAtMillis,
});
typedef $$UserPoemsTableUpdateCompanionBuilder = UserPoemsCompanion Function({
  Value<int> id,
  Value<String> poemKey,
  Value<String> title,
  Value<String> authorNames,
  Value<String> body,
  Value<String?> year,
  Value<String> language,
  Value<String> contentHash,
  Value<String?> sourceUrl,
  Value<int> createdAtMillis,
  Value<int> updatedAtMillis,
});

final class $$UserPoemsTableReferences
    extends BaseReferences<_$StudyDatabase, $UserPoemsTable, UserPoem> {
  $$UserPoemsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static MultiTypedResultKey<$UserPoemPassagesTable, List<UserPoemPassage>>
  _userPoemPassagesRefsTable(_$StudyDatabase db) =>
      MultiTypedResultKey.fromTable(
        db.userPoemPassages,
        aliasName: 'user_poems__id__user_poem_passages__user_poem_id',
      );

  $$UserPoemPassagesTableProcessedTableManager get userPoemPassagesRefs {
    final manager = $$UserPoemPassagesTableTableManager(
      $_db,
      $_db.userPoemPassages,
    ).filter((f) => f.userPoemId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(
      _userPoemPassagesRefsTable($_db),
    );
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$UserPoemsTableFilterComposer
    extends Composer<_$StudyDatabase, $UserPoemsTable> {
  $$UserPoemsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get year => $composableBuilder(
    column: $table.year,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceUrl => $composableBuilder(
    column: $table.sourceUrl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAtMillis => $composableBuilder(
    column: $table.createdAtMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => ColumnFilters(column),
  );

  Expression<bool> userPoemPassagesRefs(
    Expression<bool> Function($$UserPoemPassagesTableFilterComposer f) f,
  ) {
    final $$UserPoemPassagesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.userPoemPassages,
      getReferencedColumn: (t) => t.userPoemId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$UserPoemPassagesTableFilterComposer(
            $db: $db,
            $table: $db.userPoemPassages,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$UserPoemsTableOrderingComposer
    extends Composer<_$StudyDatabase, $UserPoemsTable> {
  $$UserPoemsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get body => $composableBuilder(
    column: $table.body,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get year => $composableBuilder(
    column: $table.year,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceUrl => $composableBuilder(
    column: $table.sourceUrl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAtMillis => $composableBuilder(
    column: $table.createdAtMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$UserPoemsTableAnnotationComposer
    extends Composer<_$StudyDatabase, $UserPoemsTable> {
  $$UserPoemsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get poemKey =>
      $composableBuilder(column: $table.poemKey, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get authorNames => $composableBuilder(
    column: $table.authorNames,
    builder: (column) => column,
  );

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<String> get year =>
      $composableBuilder(column: $table.year, builder: (column) => column);

  GeneratedColumn<String> get language =>
      $composableBuilder(column: $table.language, builder: (column) => column);

  GeneratedColumn<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => column,
  );

  GeneratedColumn<String> get sourceUrl =>
      $composableBuilder(column: $table.sourceUrl, builder: (column) => column);

  GeneratedColumn<int> get createdAtMillis => $composableBuilder(
    column: $table.createdAtMillis,
    builder: (column) => column,
  );

  GeneratedColumn<int> get updatedAtMillis => $composableBuilder(
    column: $table.updatedAtMillis,
    builder: (column) => column,
  );

  Expression<T> userPoemPassagesRefs<T extends Object>(
    Expression<T> Function($$UserPoemPassagesTableAnnotationComposer a) f,
  ) {
    final $$UserPoemPassagesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.userPoemPassages,
      getReferencedColumn: (t) => t.userPoemId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$UserPoemPassagesTableAnnotationComposer(
            $db: $db,
            $table: $db.userPoemPassages,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$UserPoemsTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $UserPoemsTable,
          UserPoem,
          $$UserPoemsTableFilterComposer,
          $$UserPoemsTableOrderingComposer,
          $$UserPoemsTableAnnotationComposer,
          $$UserPoemsTableCreateCompanionBuilder,
          $$UserPoemsTableUpdateCompanionBuilder,
          (UserPoem, $$UserPoemsTableReferences),
          UserPoem,
          PrefetchHooks Function({bool userPoemPassagesRefs})
        > {
  $$UserPoemsTableTableManager(_$StudyDatabase db, $UserPoemsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$UserPoemsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$UserPoemsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$UserPoemsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> poemKey = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> authorNames = const Value.absent(),
                Value<String> body = const Value.absent(),
                Value<String?> year = const Value.absent(),
                Value<String> language = const Value.absent(),
                Value<String> contentHash = const Value.absent(),
                Value<String?> sourceUrl = const Value.absent(),
                Value<int> createdAtMillis = const Value.absent(),
                Value<int> updatedAtMillis = const Value.absent(),
              }) => UserPoemsCompanion(
                id: id,
                poemKey: poemKey,
                title: title,
                authorNames: authorNames,
                body: body,
                year: year,
                language: language,
                contentHash: contentHash,
                sourceUrl: sourceUrl,
                createdAtMillis: createdAtMillis,
                updatedAtMillis: updatedAtMillis,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String poemKey,
                required String title,
                Value<String> authorNames = const Value.absent(),
                required String body,
                Value<String?> year = const Value.absent(),
                required String language,
                required String contentHash,
                Value<String?> sourceUrl = const Value.absent(),
                required int createdAtMillis,
                required int updatedAtMillis,
              }) => UserPoemsCompanion.insert(
                id: id,
                poemKey: poemKey,
                title: title,
                authorNames: authorNames,
                body: body,
                year: year,
                language: language,
                contentHash: contentHash,
                sourceUrl: sourceUrl,
                createdAtMillis: createdAtMillis,
                updatedAtMillis: updatedAtMillis,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$UserPoemsTable, UserPoem>(table),
                  $$UserPoemsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({userPoemPassagesRefs = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [
                if (userPoemPassagesRefs) db.userPoemPassages,
              ],
              addJoins: null,
              getPrefetchedDataCallback: (items) async {
                return [
                  if (userPoemPassagesRefs)
                    await $_getPrefetchedDataByColumns<
                      UserPoem,
                      $UserPoemsTable,
                      UserPoemPassage,
                      $UserPoemPassagesTable
                    >(
                      currentTable: table,
                      referencedTable: $$UserPoemsTableReferences
                          ._userPoemPassagesRefsTable(db),
                      managerFromTypedResult: (p0) =>
                          $$UserPoemsTableReferences(
                            db,
                            table,
                            p0,
                          ).userPoemPassagesRefs,
                      currentColumn: 'id',
                      referencedColumn: 'user_poem_id',
                      typedResults: items,
                    ),
                ];
              },
            );
          },
        ),
      );
}

typedef $$UserPoemsTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $UserPoemsTable,
      UserPoem,
      $$UserPoemsTableFilterComposer,
      $$UserPoemsTableOrderingComposer,
      $$UserPoemsTableAnnotationComposer,
      $$UserPoemsTableCreateCompanionBuilder,
      $$UserPoemsTableUpdateCompanionBuilder,
      (UserPoem, $$UserPoemsTableReferences),
      UserPoem,
      PrefetchHooks Function({bool userPoemPassagesRefs})
    >;
typedef $$UserPoemPassagesTableCreateCompanionBuilder =
    UserPoemPassagesCompanion Function({
      Value<int> id,
      required int userPoemId,
      required int startToken,
      required int endToken,
      required String searchText,
    });
typedef $$UserPoemPassagesTableUpdateCompanionBuilder =
    UserPoemPassagesCompanion Function({
      Value<int> id,
      Value<int> userPoemId,
      Value<int> startToken,
      Value<int> endToken,
      Value<String> searchText,
    });

final class $$UserPoemPassagesTableReferences
    extends
        BaseReferences<
          _$StudyDatabase,
          $UserPoemPassagesTable,
          UserPoemPassage
        > {
  $$UserPoemPassagesTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $UserPoemsTable _userPoemIdTable(_$StudyDatabase db) => db.userPoems
      .createAlias('user_poem_passages__user_poem_id__user_poems__id');

  $$UserPoemsTableProcessedTableManager get userPoemId {
    final $_column = $_itemColumn<int>('user_poem_id')!;

    final manager = $$UserPoemsTableTableManager(
      $_db,
      $_db.userPoems,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_userPoemIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$UserPoemPassagesTableFilterComposer
    extends Composer<_$StudyDatabase, $UserPoemPassagesTable> {
  $$UserPoemPassagesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get endToken => $composableBuilder(
    column: $table.endToken,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get searchText => $composableBuilder(
    column: $table.searchText,
    builder: (column) => ColumnFilters(column),
  );

  $$UserPoemsTableFilterComposer get userPoemId {
    final $$UserPoemsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.userPoemId,
      referencedTable: $db.userPoems,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$UserPoemsTableFilterComposer(
            $db: $db,
            $table: $db.userPoems,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$UserPoemPassagesTableOrderingComposer
    extends Composer<_$StudyDatabase, $UserPoemPassagesTable> {
  $$UserPoemPassagesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get endToken => $composableBuilder(
    column: $table.endToken,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get searchText => $composableBuilder(
    column: $table.searchText,
    builder: (column) => ColumnOrderings(column),
  );

  $$UserPoemsTableOrderingComposer get userPoemId {
    final $$UserPoemsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.userPoemId,
      referencedTable: $db.userPoems,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$UserPoemsTableOrderingComposer(
            $db: $db,
            $table: $db.userPoems,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$UserPoemPassagesTableAnnotationComposer
    extends Composer<_$StudyDatabase, $UserPoemPassagesTable> {
  $$UserPoemPassagesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get startToken => $composableBuilder(
    column: $table.startToken,
    builder: (column) => column,
  );

  GeneratedColumn<int> get endToken =>
      $composableBuilder(column: $table.endToken, builder: (column) => column);

  GeneratedColumn<String> get searchText => $composableBuilder(
    column: $table.searchText,
    builder: (column) => column,
  );

  $$UserPoemsTableAnnotationComposer get userPoemId {
    final $$UserPoemsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.userPoemId,
      referencedTable: $db.userPoems,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$UserPoemsTableAnnotationComposer(
            $db: $db,
            $table: $db.userPoems,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$UserPoemPassagesTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $UserPoemPassagesTable,
          UserPoemPassage,
          $$UserPoemPassagesTableFilterComposer,
          $$UserPoemPassagesTableOrderingComposer,
          $$UserPoemPassagesTableAnnotationComposer,
          $$UserPoemPassagesTableCreateCompanionBuilder,
          $$UserPoemPassagesTableUpdateCompanionBuilder,
          (UserPoemPassage, $$UserPoemPassagesTableReferences),
          UserPoemPassage,
          PrefetchHooks Function({bool userPoemId})
        > {
  $$UserPoemPassagesTableTableManager(
    _$StudyDatabase db,
    $UserPoemPassagesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$UserPoemPassagesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$UserPoemPassagesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$UserPoemPassagesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> userPoemId = const Value.absent(),
                Value<int> startToken = const Value.absent(),
                Value<int> endToken = const Value.absent(),
                Value<String> searchText = const Value.absent(),
              }) => UserPoemPassagesCompanion(
                id: id,
                userPoemId: userPoemId,
                startToken: startToken,
                endToken: endToken,
                searchText: searchText,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int userPoemId,
                required int startToken,
                required int endToken,
                required String searchText,
              }) => UserPoemPassagesCompanion.insert(
                id: id,
                userPoemId: userPoemId,
                startToken: startToken,
                endToken: endToken,
                searchText: searchText,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$UserPoemPassagesTable, UserPoemPassage>(table),
                  $$UserPoemPassagesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({userPoemId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (userPoemId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.userPoemId,
                        referencedTable: $$UserPoemPassagesTableReferences
                            ._userPoemIdTable(db),
                        referencedColumn: $$UserPoemPassagesTableReferences
                            ._userPoemIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$UserPoemPassagesTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $UserPoemPassagesTable,
      UserPoemPassage,
      $$UserPoemPassagesTableFilterComposer,
      $$UserPoemPassagesTableOrderingComposer,
      $$UserPoemPassagesTableAnnotationComposer,
      $$UserPoemPassagesTableCreateCompanionBuilder,
      $$UserPoemPassagesTableUpdateCompanionBuilder,
      (UserPoemPassage, $$UserPoemPassagesTableReferences),
      UserPoemPassage,
      PrefetchHooks Function({bool userPoemId})
    >;
typedef $$StudyChunkReviewLogsTableCreateCompanionBuilder =
    StudyChunkReviewLogsCompanion Function({
      Value<int> id,
      required int chunkId,
      required String poemKey,
      required int rating,
      required int reviewMillis,
      Value<bool> wasNewChunk,
    });
typedef $$StudyChunkReviewLogsTableUpdateCompanionBuilder =
    StudyChunkReviewLogsCompanion Function({
      Value<int> id,
      Value<int> chunkId,
      Value<String> poemKey,
      Value<int> rating,
      Value<int> reviewMillis,
      Value<bool> wasNewChunk,
    });

class $$StudyChunkReviewLogsTableFilterComposer
    extends Composer<_$StudyDatabase, $StudyChunkReviewLogsTable> {
  $$StudyChunkReviewLogsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get chunkId => $composableBuilder(
    column: $table.chunkId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get rating => $composableBuilder(
    column: $table.rating,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get wasNewChunk => $composableBuilder(
    column: $table.wasNewChunk,
    builder: (column) => ColumnFilters(column),
  );
}

class $$StudyChunkReviewLogsTableOrderingComposer
    extends Composer<_$StudyDatabase, $StudyChunkReviewLogsTable> {
  $$StudyChunkReviewLogsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get chunkId => $composableBuilder(
    column: $table.chunkId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get poemKey => $composableBuilder(
    column: $table.poemKey,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get rating => $composableBuilder(
    column: $table.rating,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get wasNewChunk => $composableBuilder(
    column: $table.wasNewChunk,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$StudyChunkReviewLogsTableAnnotationComposer
    extends Composer<_$StudyDatabase, $StudyChunkReviewLogsTable> {
  $$StudyChunkReviewLogsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get chunkId =>
      $composableBuilder(column: $table.chunkId, builder: (column) => column);

  GeneratedColumn<String> get poemKey =>
      $composableBuilder(column: $table.poemKey, builder: (column) => column);

  GeneratedColumn<int> get rating =>
      $composableBuilder(column: $table.rating, builder: (column) => column);

  GeneratedColumn<int> get reviewMillis => $composableBuilder(
    column: $table.reviewMillis,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get wasNewChunk => $composableBuilder(
    column: $table.wasNewChunk,
    builder: (column) => column,
  );
}

class $$StudyChunkReviewLogsTableTableManager
    extends
        RootTableManager<
          _$StudyDatabase,
          $StudyChunkReviewLogsTable,
          StudyChunkReviewLog,
          $$StudyChunkReviewLogsTableFilterComposer,
          $$StudyChunkReviewLogsTableOrderingComposer,
          $$StudyChunkReviewLogsTableAnnotationComposer,
          $$StudyChunkReviewLogsTableCreateCompanionBuilder,
          $$StudyChunkReviewLogsTableUpdateCompanionBuilder,
          (
            StudyChunkReviewLog,
            BaseReferences<
              _$StudyDatabase,
              $StudyChunkReviewLogsTable,
              StudyChunkReviewLog
            >,
          ),
          StudyChunkReviewLog,
          PrefetchHooks Function()
        > {
  $$StudyChunkReviewLogsTableTableManager(
    _$StudyDatabase db,
    $StudyChunkReviewLogsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StudyChunkReviewLogsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StudyChunkReviewLogsTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$StudyChunkReviewLogsTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> chunkId = const Value.absent(),
                Value<String> poemKey = const Value.absent(),
                Value<int> rating = const Value.absent(),
                Value<int> reviewMillis = const Value.absent(),
                Value<bool> wasNewChunk = const Value.absent(),
              }) => StudyChunkReviewLogsCompanion(
                id: id,
                chunkId: chunkId,
                poemKey: poemKey,
                rating: rating,
                reviewMillis: reviewMillis,
                wasNewChunk: wasNewChunk,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int chunkId,
                required String poemKey,
                required int rating,
                required int reviewMillis,
                Value<bool> wasNewChunk = const Value.absent(),
              }) => StudyChunkReviewLogsCompanion.insert(
                id: id,
                chunkId: chunkId,
                poemKey: poemKey,
                rating: rating,
                reviewMillis: reviewMillis,
                wasNewChunk: wasNewChunk,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$StudyChunkReviewLogsTable, StudyChunkReviewLog>(
                    table,
                  ),
                  BaseReferences<
                    _$StudyDatabase,
                    $StudyChunkReviewLogsTable,
                    StudyChunkReviewLog
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$StudyChunkReviewLogsTableProcessedTableManager =
    ProcessedTableManager<
      _$StudyDatabase,
      $StudyChunkReviewLogsTable,
      StudyChunkReviewLog,
      $$StudyChunkReviewLogsTableFilterComposer,
      $$StudyChunkReviewLogsTableOrderingComposer,
      $$StudyChunkReviewLogsTableAnnotationComposer,
      $$StudyChunkReviewLogsTableCreateCompanionBuilder,
      $$StudyChunkReviewLogsTableUpdateCompanionBuilder,
      (
        StudyChunkReviewLog,
        BaseReferences<
          _$StudyDatabase,
          $StudyChunkReviewLogsTable,
          StudyChunkReviewLog
        >,
      ),
      StudyChunkReviewLog,
      PrefetchHooks Function()
    >;

class $StudyDatabaseManager {
  final _$StudyDatabase _db;
  $StudyDatabaseManager(this._db);
  $$StudyCardsTableTableManager get studyCards =>
      $$StudyCardsTableTableManager(_db, _db.studyCards);
  $$StudyReviewLogsTableTableManager get studyReviewLogs =>
      $$StudyReviewLogsTableTableManager(_db, _db.studyReviewLogs);
  $$StudyChunksTableTableManager get studyChunks =>
      $$StudyChunksTableTableManager(_db, _db.studyChunks);
  $$RecentPoemsTableTableManager get recentPoems =>
      $$RecentPoemsTableTableManager(_db, _db.recentPoems);
  $$UserPoemsTableTableManager get userPoems =>
      $$UserPoemsTableTableManager(_db, _db.userPoems);
  $$UserPoemPassagesTableTableManager get userPoemPassages =>
      $$UserPoemPassagesTableTableManager(_db, _db.userPoemPassages);
  $$StudyChunkReviewLogsTableTableManager get studyChunkReviewLogs =>
      $$StudyChunkReviewLogsTableTableManager(_db, _db.studyChunkReviewLogs);
}

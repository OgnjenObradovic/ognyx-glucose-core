import 'dart:io';

import 'package:ognyx_glucose_core/ognyx_glucose_core.dart';

final _origin = DateTime.utc(2030, 1, 1);
final _range = GlucoseRange(lower: 3.9, upper: 10);
const _five = Duration(minutes: 5);
DateTime _at(int minute) => _origin.add(Duration(minutes: minute));
GlucoseReading _r(int minute, double value) =>
    GlucoseReading(atUtc: _at(minute), mmolL: value);
Duration _utc(DateTime _) => Duration.zero;

void _check(bool condition, String label) {
  if (!condition) throw StateError(label);
}

void _near(double actual, double expected) {
  _check(actual.isFinite && (actual - expected).abs() < 1e-9,
      'Expected $expected, got $actual');
}

void _rejects<T extends Object>(void Function() operation) {
  try {
    operation();
  } on T {
    return;
  }
  throw StateError('Expected $T');
}

TimeInRange _time(GlucoseSeries data, int start, int end) => data
    .timeInRange(_range, startUtc: _at(start), endUtc: _at(end), maxGap: _five);

ObservedTrend? _trend(GlucoseSeries data, int minute) =>
    data.observedTrend(asOfUtc: _at(minute), maxAge: _five, maxGap: _five);

// Explicit checks also run when Dart assertions are disabled.
void main() {
  final cases = <String, void Function()>{
    'fractional minutes are preserved': () {
      final end = _origin.add(const Duration(seconds: 30));
      final data = GlucoseSeries([
        _r(0, 6),
        GlucoseReading(atUtc: end, mmolL: 7),
      ]);
      final t = data.timeInRange(_range,
          startUtc: _origin.add(const Duration(milliseconds: 125)),
          endUtc: end,
          maxGap: _five);
      _check(t.inRange.inMilliseconds == 29875, 'subsecond clipping');
      _near(
          data
              .observedTrend(asOfUtc: end, maxAge: _five, maxGap: _five)!
              .mmolLPerMinute,
          2);
      _check(
          data.observedTrend(
                  asOfUtc: end.add(_five).add(const Duration(milliseconds: 1)),
                  maxAge: _five,
                  maxGap: _five) ==
              null,
          'just beyond maximum age');
    },
    'bin endpoints, unordered multi-day profile and repeated values': () {
      final data = GlucoseSeries(
          [_r(1440, 6), _r(15, 11), _r(14, 6), _r(0, 6), _r(0, 6)]);
      final bins = data.dailyProfile(binMinutes: 15, offsetAt: _utc);
      _check(bins.first.samples == 3 && bins.first.days == 2,
          'duplicate across bins');
      _near(bins.first.percentiles!.p05, 6);
      _near(bins.first.percentiles!.p95, 6);
      _near(bins[1].percentiles!.p50, 11);
      _check(bins.last.startMinute == 1425 && bins.last.percentiles == null,
          'end of day');
    },
    'invalid measurements and limits': () {
      for (final value in [
        0.0,
        -0.1,
        double.nan,
        double.infinity,
        double.negativeInfinity
      ]) {
        _rejects<ArgumentError>(() => _r(0, value));
        _rejects<ArgumentError>(() => GlucoseRange(lower: value, upper: 10));
        _rejects<ArgumentError>(() => GlucoseRange(lower: 3, upper: value));
      }
      _rejects<ArgumentError>(() => GlucoseRange(lower: 5, upper: 5));
      _rejects<ArgumentError>(() => GlucoseRange(lower: 6, upper: 5));
      _rejects<ArgumentError>(
          () => GlucoseReading(atUtc: DateTime(2030), mmolL: 5));
    },
    'ordered immutable snapshot, duplicate replay': () {
      final input = [_r(2, 6), _r(1, 5), _r(2, 6)];
      final series = GlucoseSeries(input);
      input.clear();
      _check(
          series.readings.length == 2 && series.readings.first.atUtc == _at(1),
          'ordering');
      _rejects<UnsupportedError>(() => series.readings.clear());
      _rejects<ArgumentError>(() => GlucoseSeries([_r(0, 4), _r(0, 4.01)]));
    },
    'empty series reports unknown, not zero percent': () {
      final data = GlucoseSeries([]);
      _check(data.summarize(_range) == null, 'summary');
      final t = _time(data, 0, 20);
      _check(t.percentages == null && t.missing == t.window, 'uncovered');
      _near(t.coveragePercent, 0);
      _check(_trend(data, 0) == null, 'trend');
      final profile = data.dailyProfile(binMinutes: 15, offsetAt: _utc);
      _check(
          profile.length == 96 && profile.every((b) => b.percentiles == null),
          'bins');
    },
    'single sample cannot imply elapsed time or trend': () {
      final data = GlucoseSeries([_r(0, 7)]);
      final stats = data.summarize(_range)!;
      _near(stats.populationSdMmolL, 0);
      _near(stats.cvPercent, 0);
      _check(_time(data, 0, 5).percentages == null && _trend(data, 1) == null,
          'no pair');
    },
    'both boundaries included without rounding': () {
      final stats =
          GlucoseSeries([_r(0, 3.8999), _r(1, 3.9), _r(2, 10), _r(3, 10.0001)])
              .summarize(_range)!;
      _check(stats.count == 4, 'count');
      _near(stats.percentages.below, 25);
      _near(stats.percentages.inRange, 50);
      _near(stats.percentages.above, 25);
    },
    'population statistics and numeric overflow': () {
      final stats = GlucoseSeries([_r(1, 4), _r(2, 8)]).summarize(_range)!;
      _near(stats.meanMmolL, 6);
      _near(stats.populationSdMmolL, 2);
      _near(stats.cvPercent, 100 / 3);
      _rejects<StateError>(() =>
          GlucoseSeries([_r(0, 1), _r(1, double.maxFinite)]).summarize(_range));
    },
    'time weights differ from sample weights': () {
      final data = GlucoseSeries(
          [_r(0, 3), _r(1, 3.9), _r(6, 10), _r(8, 11), _r(10, 7)]);
      _near(data.summarize(_range)!.percentages.inRange, 60);
      final t = _time(data, 0, 10);
      _near(t.percentages!.below, 10);
      _near(t.percentages!.inRange, 70);
      _near(t.percentages!.above, 20);
      _near(t.coveragePercent, 100);
    },
    'long gaps excluded before clipping, no extrapolation': () {
      final data = GlucoseSeries([_r(0, 6), _r(5, 11), _r(11, 3), _r(16, 4)]);
      final t = _time(data, -1, 19);
      _near(t.coveragePercent, 50);
      _near(t.percentages!.inRange, 50);
      _check(t.above == Duration.zero && t.missing.inMinutes == 10, 'missing');
      _check(_time(data, 6, 8).percentages == null, 'short window in long gap');
      _check(_time(data, 16, 19).percentages == null, 'after last');
      _check(_time(data, -5, 0).percentages == null, 'before first');
    },
    'window clips eligible pairs at both ends': () {
      final data = GlucoseSeries([_r(0, 6), _r(5, 3), _r(10, 11)]);
      final t = _time(data, 2, 6);
      _near(t.percentages!.inRange, 75);
      _near(t.percentages!.below, 25);
      _check(t.covered == t.window, 'bounded');
    },
    'invalid windows and clock inputs': () {
      final data = GlucoseSeries([]);
      _rejects<ArgumentError>(() => _time(data, 3, 3));
      _rejects<ArgumentError>(() => _time(data, 5, 4));
      _rejects<ArgumentError>(() => data.timeInRange(_range,
          startUtc: _at(0), endUtc: _at(1), maxGap: Duration.zero));
      _rejects<ArgumentError>(() => data.timeInRange(_range,
          startUtc: DateTime(2030), endUtc: _at(1), maxGap: _five));
      _rejects<ArgumentError>(() => data.observedTrend(
          asOfUtc: DateTime(2030), maxAge: _five, maxGap: _five));
      _rejects<ArgumentError>(() => data.observedTrend(
          asOfUtc: _at(0), maxAge: Duration.zero, maxGap: _five));
    },
    'daily profile uses one median per day per bin': () {
      final data = GlucoseSeries([_r(0, 2), _r(5, 6), _r(1440, 8)]);
      final profile = data.dailyProfile(binMinutes: 15, offsetAt: _utc);
      final b = profile.first;
      _check(b.days == 2 && b.samples == 3 && profile[1].startMinute == 15,
          'weights');
      final p = b.percentiles!;
      _near(p.p05, 4.2);
      _near(p.p25, 5);
      _near(p.p50, 6);
      _near(p.p75, 7);
      _near(p.p95, 7.8);
      _rejects<UnsupportedError>(() => profile.clear());
    },
    'date rollover and offset changes': () {
      final data = GlucoseSeries([_r(-30, 4), _r(30, 8), _r(1470, 12)]);
      final bin = data.dailyProfile(
          binMinutes: 60,
          offsetAt: (t) => Duration(hours: t.isBefore(_origin) ? 2 : 1))[1];
      _check(bin.days == 2 && bin.samples == 3, 'repeated local hour');
      _near(bin.percentiles!.p50, 9);
      final west = data.dailyProfile(
          binMinutes: 60, offsetAt: (_) => const Duration(hours: -1));
      _check(west[23].days == 2, 'negative offset');
    },
    'fractional-hour offset groups readings across local midnight': () {
      // UTC 18:14 is local 23:59 at +05:45; 18:15 and 18:16 are on
      // the next local date. The next day contributes one reading.
      final data = GlucoseSeries([
        _r(18 * 60 + 14, 6),
        _r(18 * 60 + 15, 4),
        _r(18 * 60 + 16, 6),
        _r(1440 + 18 * 60 + 15, 11),
      ]);
      final bins = data.dailyProfile(
          binMinutes: 15,
          offsetAt: (_) => const Duration(hours: 5, minutes: 45));
      _check(bins.length == 96, '15-minute bins');
      final first = bins.first;
      final last = bins.last;
      _check(first.startMinute == 0 && first.days == 2 && first.samples == 3,
          'two local dates in the midnight bin');
      _check(last.startMinute == 1425 && last.days == 1 && last.samples == 1,
          'one reading before local midnight');
      // Daily medians 5 and 11 have equal weight: (5 + 11) / 2 = 8,
      // rather than the pooled three-reading median of 6.
      _near(first.percentiles!.p50, 8);
      _near(last.percentiles!.p50, 6);
      for (final bin in [bins[1], bins[bins.length - 2]]) {
        _check(bin.days == 0 && bin.samples == 0 && bin.percentiles == null,
            'empty bin next to midnight');
      }
    },
    'nonexistent local hour remains missing': () {
      final bins = GlucoseSeries([_r(30, 4), _r(60, 7)]).dailyProfile(
          binMinutes: 60,
          offsetAt: (t) => Duration(hours: t.isBefore(_at(60)) ? 1 : 2));
      _check(bins[1].days == 1 && bins[2].days == 0 && bins[3].days == 1,
          'spring transition');
    },
    'reject invalid profile widths and offsets': () {
      final data = GlucoseSeries([_r(2, 5)]);
      for (final width in [-1, 0, 7, 1441]) {
        _rejects<ArgumentError>(
            () => data.dailyProfile(binMinutes: width, offsetAt: _utc));
      }
      for (final offset in [
        const Duration(days: 1),
        const Duration(seconds: 30)
      ]) {
        _rejects<ArgumentError>(
            () => data.dailyProfile(binMinutes: 15, offsetAt: (_) => offset));
      }
    },
    'future readings cannot affect the current direction': () {
      final data = GlucoseSeries([_r(0, 4), _r(5, 6), _r(7, 5), _r(8, 5)]);
      _check(_trend(data, 4) == null, 'insufficient history');
      _check(_trend(data, 6)!.direction == TrendDirection.rising, 'rise');
      _near(_trend(data, 6)!.mmolLPerMinute, 0.4);
      _check(_trend(data, 7)!.direction == TrendDirection.falling, 'fall');
      _near(_trend(data, 7)!.mmolLPerMinute, -0.5);
      _check(_trend(data, 8)!.direction == TrendDirection.unchanged, 'flat');
    },
    'staleness, gap and recovery after another valid pair': () {
      final data =
          GlucoseSeries([_r(0, 5), _r(5, 7), _r(5, 7), _r(14, 6), _r(15, 5)]);
      _check(_trend(data, 10) != null, 'inclusive age boundary');
      _check(_trend(data, 11) == null, 'duplicate cannot renew freshness');
      _check(_trend(data, 14) == null, 'gap');
      _check(_trend(data, 15)!.direction == TrendDirection.falling, 'new pair');
    },
  };
  for (final entry in cases.entries) {
    try {
      entry.value();
    } catch (_) {
      stderr.writeln('Failed: ${entry.key}');
      rethrow;
    }
  }
  stdout.writeln('Passed ${cases.length} synthetic checks');
}

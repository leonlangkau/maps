/**
 * Just enough of OpenStreetMap's opening_hours syntax to answer "open now?"
 * for a servo: "24/7", "Mo-Fr 06:00-22:00; Sa,Su 07:00-21:00", overnight
 * spans like "Mo-Su 05:00-01:00", and "off". Anything fancier (public
 * holidays, months, sunrise) returns null, meaning unknown, and the station is
 * never hidden for being unknown.
 */

const DAYS = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];

type Interval = [number, number];

interface Week {
  own: Interval[][];
  /** Overnight spill from the previous day's rule, indexed by the day it lands on. */
  spill: Interval[][];
}

function parseTime(raw: string): number | null {
  const m = /^(\d{1,2}):(\d{2})$/.exec(raw);
  if (!m) return null;
  const h = Number(m[1]);
  const min = Number(m[2]);
  if (h > 24 || min > 59 || (h === 24 && min !== 0)) return null;
  return h * 60 + min;
}

function parseDays(raw: string): number[] | null {
  const out = new Set<number>();
  for (const part of raw.split(',')) {
    const range = /^(Mo|Tu|We|Th|Fr|Sa|Su)(?:-(Mo|Tu|We|Th|Fr|Sa|Su))?$/.exec(part.trim());
    if (!range) return null;
    const a = DAYS.indexOf(range[1]!);
    const b = range[2] ? DAYS.indexOf(range[2]) : a;
    for (let d = a; ; d = (d + 1) % 7) {
      out.add(d);
      if (d === b) break;
    }
  }
  return [...out];
}

export function parseOpeningHours(spec: string | null | undefined): Week | null {
  if (!spec) return null;
  const text = spec.trim();
  const week: Week = {
    own: Array.from({ length: 7 }, () => []),
    spill: Array.from({ length: 7 }, () => []),
  };

  if (text === '24/7') {
    for (let d = 0; d < 7; d++) week.own[d] = [[0, 1440]];
    return week;
  }

  for (const rawRule of text.split(';')) {
    const rule = rawRule.trim();
    if (!rule) continue;

    // Public and school holiday rules can't be evaluated without a calendar;
    // skipping them is right on every ordinary day.
    if (/^(PH|SH)\b/.test(rule)) continue;

    const m = /^((?:(?:Mo|Tu|We|Th|Fr|Sa|Su)(?:-(?:Mo|Tu|We|Th|Fr|Sa|Su))?,?)+)?\s*(.*)$/.exec(rule);
    if (!m) return null;
    const days = m[1] ? parseDays(m[1].replace(/,$/, '')) : [0, 1, 2, 3, 4, 5, 6];
    if (!days) return null;
    const body = (m[2] ?? '').trim();

    let intervals: Interval[] = [];
    let spills: Interval[] = [];
    if (body === 'off' || body === 'closed') {
      intervals = [];
    } else if (body === '24/7' || body === '00:00-24:00') {
      intervals = [[0, 1440]];
    } else {
      for (const span of body.split(',')) {
        const t = /^(\d{1,2}:\d{2})-(\d{1,2}:\d{2})\+?$/.exec(span.trim());
        if (!t) return null;
        const start = parseTime(t[1]!);
        const end = parseTime(t[2]!);
        if (start == null || end == null) return null;
        if (end > start) intervals.push([start, end]);
        else {
          intervals.push([start, 1440]);
          if (end > 0) spills.push([0, end]);
        }
      }
    }

    // A later rule replaces earlier ones for the days it names.
    for (const d of days) {
      week.own[d] = intervals;
      week.spill[(d + 1) % 7] = spills;
    }
  }
  return week;
}

/** weekday 0 = Monday; minuteOfDay 0..1439. Null when the spec can't be read. */
export function isOpenAt(
  spec: string | null | undefined,
  weekday: number,
  minuteOfDay: number,
): boolean | null {
  const week = parseOpeningHours(spec);
  if (!week) return null;
  const inside = (list: Interval[]) =>
    list.some(([a, b]) => minuteOfDay >= a && minuteOfDay < b);
  return inside(week.own[weekday]!) || inside(week.spill[weekday]!);
}

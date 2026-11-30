import { SUPABASE_ANON_KEY, SUPABASE_URL } from '../config';
import { MOODS } from './moods';
import { WEB_URL } from './platform';

/** Бесплатное приложение для виджетов на iPhone. */
export const SCRIPTABLE_APP_STORE = 'https://apps.apple.com/app/scriptable/id1405459188';

/**
 * Скрипт виджета Remedy для приложения Scriptable (iPhone).
 * Ключ виджета уже вписан: пользователь просто вставляет скрипт в Scriptable.
 * Скрипт ходит только в функцию widget_data и видит только данные для виджета.
 */
export function buildWidgetScript(token: string): string {
  const url = process.env.EXPO_PUBLIC_SUPABASE_URL || SUPABASE_URL;
  const key = process.env.EXPO_PUBLIC_SUPABASE_ANON_KEY || SUPABASE_ANON_KEY;
  const moods = JSON.stringify(Object.fromEntries(MOODS.map((m) => [m.emoji, m.label])));
  return String.raw`// Remedy 💞 — виджет для iPhone
// Как добавить: удерживайте палец на экране «Домой» → «+» → Scriptable →
// выберите размер → «Добавить виджет». Нажмите на виджет → Script → Remedy.
// Работает и на экране блокировки. Ключ ниже — личный, никому его не отправляйте.

const TOKEN = "${token}";
const API = "${url}/rest/v1/rpc/widget_data";
const KEY = "${key}";
const APP = "${WEB_URL}/";
const MOODS = ${moods};

const C = {
  bgTop: new Color("#FFF1F5"), bgBottom: new Color("#F9C4D5"),
  text: new Color("#3A2230"), muted: new Color("#8E6B7A"), accent: new Color("#B23A63"),
};
const PET_MOOD = { happy: "счастлив 💞", ok: "в хорошем настроении", sad: "скучает по вам", sleepy: "сладко спит" };
const PET_EMOJI = { dog: "🐶", bunny: "🐰", bear: "🐻" };
const fm = FileManager.local();
const cacheDir = fm.joinPath(fm.cacheDirectory(), "remedy-widget");
if (!fm.fileExists(cacheDir)) fm.createDirectory(cacheDir, true);
const cacheFile = fm.joinPath(cacheDir, "data.json");

function plural(n, one, few, many) {
  const a = Math.abs(n) % 100, b = a % 10;
  if (a > 10 && a < 20) return many;
  if (b > 1 && b < 5) return few;
  if (b === 1) return one;
  return many;
}
const daysWord = (n) => plural(n, "день", "дня", "дней");

function ago(iso) {
  if (!iso) return "";
  const m = Math.round((Date.now() - new Date(iso).getTime()) / 60000);
  if (m < 2) return "только что";
  if (m < 60) return m + " мин назад";
  const h = Math.round(m / 60);
  if (h < 24) return h + " ч назад";
  const d = Math.round(h / 24);
  return d + " " + daysWord(d) + " назад";
}

async function loadData() {
  try {
    const r = new Request(API);
    r.method = "POST";
    r.timeoutInterval = 15;
    r.headers = { apikey: KEY, "Content-Type": "application/json" };
    r.body = JSON.stringify({ p_token: TOKEN });
    const data = await r.loadJSON();
    if (data && !data.error && !data.message) fm.writeString(cacheFile, JSON.stringify(data));
    if (data && data.message) throw new Error(data.message);
    return data;
  } catch (e) {
    // нет сети — показываем последние сохранённые данные
    if (fm.fileExists(cacheFile)) return JSON.parse(fm.readString(cacheFile));
    return { error: "offline" };
  }
}

async function kittenImage(mood) {
  const file = fm.joinPath(cacheDir, "kitten-" + mood + ".png");
  if (fm.fileExists(file)) return fm.readImage(file);
  try {
    const img = await new Request(APP + "widget/kitten-" + mood + ".png").loadImage();
    fm.writeImage(file, img);
    return img;
  } catch (e) {
    return null;
  }
}

function text(stack, value, size, color, opts) {
  const t = stack.addText(String(value));
  const weight = (opts && opts.weight) || "regular";
  t.font = weight === "heavy" ? Font.heavyRoundedSystemFont(size) : weight === "bold" ? Font.boldRoundedSystemFont(size) : Font.mediumRoundedSystemFont(size);
  t.textColor = color;
  t.lineLimit = (opts && opts.lines) || 1;
  t.minimumScaleFactor = 0.6;
  if (opts && opts.center) t.centerAlignText();
  return t;
}

async function addPet(stack, d, size) {
  const kind = d.petKind || "cat";
  if (kind === "cat") {
    const img = await kittenImage(d.petMood || "ok");
    if (img) {
      const wi = stack.addImage(img);
      wi.imageSize = new Size(size, size);
      wi.centerAlignImage();
      return;
    }
  }
  text(stack, PET_EMOJI[kind] || "🐱", size * 0.7, C.text, { center: true });
}

function partnerLine(d) {
  const p = d.partner;
  if (!p) return null;
  const label = MOODS[p.mood] || "";
  return { name: p.name, emoji: p.mood || "💭", label: label, note: p.note, ago: ago(p.moodAt) };
}

function daysLine(d) {
  return d.daysTogether == null ? "Укажите дату начала" : d.daysTogether + " " + daysWord(d.daysTogether) + " вместе";
}

async function build(d, family) {
  const w = new ListWidget();
  w.url = APP;
  w.refreshAfterDate = new Date(Date.now() + 15 * 60 * 1000);
  const lock = family && family.indexOf("accessory") === 0;
  if (!lock) {
    const g = new LinearGradient();
    g.colors = [C.bgTop, C.bgBottom];
    g.locations = [0, 1];
    w.backgroundGradient = g;
  }

  if (d.error) {
    const msg = d.error === "bad_token" ? "Ключ виджета устарел. Скопируйте скрипт заново: Remedy → Настройки → Виджет"
      : d.error === "no_couple" ? "Пригласите партнёра в Remedy 💞" : "Нет связи с Remedy";
    if (lock) { text(w, "💞 " + msg, 12, Color.white(), { lines: 3 }); return w; }
    w.setPadding(14, 14, 14, 14);
    text(w, "Remedy 💞", 14, C.accent, { weight: "bold" });
    w.addSpacer(6);
    text(w, msg, 12, C.text, { lines: 4 });
    return w;
  }

  const p = partnerLine(d);
  const petLine = (d.petName || "Котик") + " " + (PET_MOOD[d.petMood] || "");

  if (family === "accessoryInline") {
    text(w, "💞 " + (d.daysTogether == null ? "" : d.daysTogether + " " + daysWord(d.daysTogether)) + (p ? " · " + p.name + " " + p.emoji : ""), 12, Color.white());
    return w;
  }
  if (family === "accessoryCircular") {
    w.addAccessoryWidgetBackground = true;
    text(w, d.daysTogether == null ? "💞" : d.daysTogether, 16, Color.white(), { weight: "heavy", center: true });
    text(w, d.daysTogether == null ? "" : daysWord(d.daysTogether), 9, Color.white(), { center: true });
    return w;
  }
  if (family === "accessoryRectangular") {
    text(w, "💞 " + daysLine(d), 13, Color.white(), { weight: "bold" });
    if (p) text(w, p.name + " " + p.emoji + (p.label ? " " + p.label : ""), 12, Color.white());
    text(w, "🐱 " + petLine, 12, Color.white());
    return w;
  }

  if (family === "small" || !family) {
    w.setPadding(10, 10, 12, 10);
    const top = w.addStack();
    top.addSpacer();
    await addPet(top, d, 78);
    top.addSpacer();
    w.addSpacer(4);
    text(w, d.petName || "Котик", 13, C.text, { weight: "bold", center: true });
    text(w, PET_MOOD[d.petMood] || "", 11, C.muted, { center: true });
    w.addSpacer();
    text(w, "💞 " + (d.daysTogether == null ? "Remedy" : d.daysTogether + " " + daysWord(d.daysTogether)), 13, C.accent, { weight: "bold", center: true });
    return w;
  }

  // средний и большой
  const big = family === "large" || family === "extraLarge";
  w.setPadding(14, 14, 14, 16);
  const row = w.addStack();
  row.centerAlignContent();
  const left = row.addStack();
  left.layoutVertically();
  left.centerAlignContent();
  await addPet(left, d, big ? 160 : 100);
  row.addSpacer(12);
  const right = row.addStack();
  right.layoutVertically();
  if (d.daysTogether != null) {
    text(right, d.daysTogether, big ? 40 : 32, C.accent, { weight: "heavy" });
    text(right, daysWord(d.daysTogether) + " вместе 💞", 12, C.muted);
  } else {
    text(right, "Remedy 💞", 18, C.accent, { weight: "bold" });
  }
  right.addSpacer(8);
  if (p) {
    const pr = right.addStack();
    pr.centerAlignContent();
    text(pr, p.emoji, 24, C.text);
    pr.addSpacer(6);
    const pc = pr.addStack();
    pc.layoutVertically();
    text(pc, p.name, 13, C.text, { weight: "bold" });
    text(pc, p.label || "настроение не отмечено", 11, C.muted);
  }
  right.addSpacer(4);
  text(right, "🐱 " + petLine, 11, C.muted);

  if (big) {
    w.addSpacer(12);
    if (p && p.note) {
      text(w, "«" + p.note + "»", 15, C.text, { lines: 2 });
      text(w, p.ago, 11, C.muted);
      w.addSpacer(10);
    }
    if (d.nextEvent) {
      const ev = d.nextEvent;
      const when = ev.days === 0 ? "сегодня" : ev.days === 1 ? "завтра" : "через " + ev.days + " " + daysWord(ev.days);
      text(w, ev.emoji + " " + ev.title + " — " + when, 14, C.text, { weight: "bold", lines: 2 });
    }
    w.addSpacer();
  }
  return w;
}

const data = await loadData();
const family = config.widgetFamily || "medium";
const widget = await build(data, family);
if (config.runsInWidget || config.runsInAccessoryWidget) {
  Script.setWidget(widget);
} else {
  await widget.presentMedium();
}
Script.complete();
`;
}

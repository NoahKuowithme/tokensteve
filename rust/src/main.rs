//! TokenSteve backend (Rust).
//!
//! Reads local CLI session logs (Codex, Claude Code, Gemini CLI, OpenCode)
//! and, when an admin key is configured, the OpenAI / Anthropic organization
//! usage APIs. Prints JSON for the KDE Plasma plasmoid or a text table.
//!
//! Only external tools: `curl` for the two HTTPS APIs and `sqlite3` for the
//! OpenCode database (both declared as package dependencies). API keys come
//! from the environment or ~/.config/tokensteve/config.json (0600) and are
//! never printed; curl receives them via stdin config, not argv.

use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

const VERSION: &str = "0.33.19";
const CACHE_VERSION: u64 = 4;
const PERIODS: [&str; 3] = ["today", "7d", "30d"];
const PERIOD_LIMITS: [i64; 3] = [0, 6, 29];

// ---------------------------------------------------------------- time ----
fn now_epoch() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// UTC offset from the system zoneinfo file (TZif), so a poll does not
/// spawn `date`. Falls back to `date +%z` on any parse failure; a TZ env
/// override also takes the fallback so its semantics stay exact.
fn tzif_offset() -> Option<i64> {
    if std::env::var_os("TZ").is_some() {
        return None;
    }
    let data = std::fs::read("/etc/localtime").ok()?;
    let be32 = |b: &[u8]| -> Option<i64> {
        Some(i32::from_be_bytes(b.get(..4)?.try_into().ok()?) as i64)
    };
    let be64 = |b: &[u8]| -> Option<i64> {
        Some(i64::from_be_bytes(b.get(..8)?.try_into().ok()?))
    };
    // Header counts: isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt.
    let counts = |h: &[u8]| -> Option<[usize; 6]> {
        let mut c = [0usize; 6];
        for i in 0..6 {
            c[i] = be32(h.get(20 + i * 4..)?)? as usize;
        }
        Some(c)
    };
    if data.get(..4)? != b"TZif" {
        return None;
    }
    let version = *data.get(4)?;
    let mut off = 44usize;
    let mut c = counts(&data)?;
    if version >= b'2' {
        // Skip the v1 block, then read the v2 header + 64-bit transitions.
        off += c[3] * 5 + c[4] * 6 + c[5] + c[2] * 8 + c[1] + c[0];
        if data.get(off..off + 4)? != b"TZif" {
            return None;
        }
        c = counts(data.get(off..)?)?;
        off += 44;
        let now = now_epoch();
        let mut chosen: Option<usize> = None;
        for i in 0..c[3] {
            let t = be64(data.get(off + i * 8..)?)?;
            if t <= now {
                chosen = Some(*data.get(off + c[3] * 8 + i)? as usize);
            } else {
                break;
            }
        }
        let types = off + c[3] * 9;
        // Before the first transition, TZif readers use the first
        // non-DST type (or type 0); mirror that.
        let idx = match chosen {
            Some(i) => i,
            None => (0..c[4])
                .find(|&i| data.get(types + i * 6 + 4) == Some(&0))
                .unwrap_or(0),
        };
        return be32(data.get(types + idx * 6..)?);
    }
    // v1-only file: 32-bit transitions.
    let now = now_epoch();
    let mut chosen: Option<usize> = None;
    for i in 0..c[3] {
        let t = be32(data.get(off + i * 4..)?)?;
        if t <= now {
            chosen = Some(*data.get(off + c[3] * 4 + i)? as usize);
        } else {
            break;
        }
    }
    let types = off + c[3] * 5;
    let idx = match chosen {
        Some(i) => i,
        None => (0..c[4])
            .find(|&i| data.get(types + i * 6 + 4) == Some(&0))
            .unwrap_or(0),
    };
    be32(data.get(types + idx * 6..)?)
}

fn local_offset() -> i64 {
    use std::sync::OnceLock;
    static OFFSET: OnceLock<i64> = OnceLock::new();
    *OFFSET.get_or_init(|| {
        if let Some(offset) = tzif_offset() {
            return offset;
        }
        if let Ok(out) = Command::new("date").arg("+%z").output() {
            let text = String::from_utf8_lossy(&out.stdout);
            let text = text.trim();
            if text.len() == 5 {
                let sign = if text.starts_with('-') { -1 } else { 1 };
                let hours: i64 = text[1..3].parse().unwrap_or(0);
                let mins: i64 = text[3..5].parse().unwrap_or(0);
                return sign * (hours * 3600 + mins * 60);
            }
        }
        0
    })
}

fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = if m > 2 { m - 3 } else { m + 9 } as i64;
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

fn today_days() -> i64 {
    use std::sync::OnceLock;
    static TODAY: OnceLock<i64> = OnceLock::new();
    *TODAY.get_or_init(|| local_days(now_epoch()))
}

fn local_days(epoch: i64) -> i64 {
    (epoch + local_offset()).div_euclid(86_400)
}

fn format_local(epoch: i64) -> String {
    let shifted = epoch + local_offset();
    let days = shifted.div_euclid(86_400);
    let secs = shifted.rem_euclid(86_400);
    let (y, m, d) = civil_from_days(days);
    let off = local_offset();
    let sign = if off < 0 { '-' } else { '+' };
    let off = off.abs();
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}{}{:02}:{:02}",
        y, m, d,
        secs / 3600, (secs % 3600) / 60, secs % 60,
        sign, off / 3600, (off % 3600) / 60
    )
}

fn parse_ts(value: &Value) -> Option<i64> {
    match value {
        Value::Number(n) => {
            let v = n.as_f64()?;
            Some(if v > 1e11 { (v / 1000.0) as i64 } else { v as i64 })
        }
        Value::String(s) => parse_iso(s),
        _ => None,
    }
}

fn parse_iso(text: &str) -> Option<i64> {
    let text = text.trim();
    if text.len() < 19 {
        return None;
    }
    let num = |a: usize, b: usize| text.get(a..b)?.parse::<i64>().ok();
    let year = num(0, 4)?;
    let month = num(5, 7)? as u32;
    let day = num(8, 10)? as u32;
    let hour = num(11, 13)?;
    let min = num(14, 16)?;
    let sec = num(17, 19)?;
    let rest = &text[19..];
    let offset = if rest.starts_with('Z') || rest.is_empty() {
        0
    } else {
        let tail = rest.trim_start_matches(|c: char| c == '.' || c.is_ascii_digit());
        if tail.starts_with('Z') || tail.is_empty() {
            0
        } else {
            let sign = if tail.starts_with('-') { -1 } else { 1 };
            let digits: String = tail.chars().filter(|c| c.is_ascii_digit()).collect();
            if digits.len() < 4 {
                return None;
            }
            let h: i64 = digits[0..2].parse().ok()?;
            let m: i64 = digits[2..4].parse().ok()?;
            sign * (h * 3600 + m * 60)
        }
    };
    Some(days_from_civil(year, month, day) * 86_400 + hour * 3600 + min * 60 + sec - offset)
}

// --------------------------------------------------------------- paths ----
fn home_dir() -> PathBuf {
    for var in ["TOKENSTEVE_HOME", "AI_TOKEN_MONITOR_HOME"] {
        if let Ok(v) = std::env::var(var) {
            if !v.is_empty() {
                return PathBuf::from(v);
            }
        }
    }
    PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/".into()))
}

fn config_dir() -> PathBuf {
    match std::env::var("XDG_CONFIG_HOME") {
        Ok(v) if !v.is_empty() => PathBuf::from(v),
        _ => home_dir().join(".config"),
    }
}

fn cache_dir() -> PathBuf {
    let base = match std::env::var("XDG_CACHE_HOME") {
        Ok(v) if !v.is_empty() => PathBuf::from(v),
        _ => home_dir().join(".cache"),
    };
    base.join("tokensteve")
}

fn load_config() -> Map<String, Value> {
    for name in ["tokensteve", "ai-token-monitor"] {
        let path = config_dir().join(name).join("config.json");
        if let Ok(text) = std::fs::read_to_string(&path) {
            if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(&text) {
                return map;
            }
        }
    }
    Map::new()
}

fn cfg_value(config: &Map<String, Value>, key: &str, env_names: &[&str]) -> String {
    for name in env_names {
        if let Ok(v) = std::env::var(name) {
            if !v.trim().is_empty() {
                return v.trim().to_string();
            }
        }
    }
    config.get(key).and_then(|v| v.as_str()).unwrap_or("").trim().to_string()
}

fn num(value: Option<&Value>) -> u64 {
    match value {
        Some(Value::Number(n)) => n.as_u64().unwrap_or_else(|| {
            n.as_f64().map(|f| if f > 0.0 { f as u64 } else { 0 }).unwrap_or(0)
        }),
        _ => 0,
    }
}

fn str_field(value: &Value, key: &str) -> String {
    str_ref(value, key).to_string()
}

fn str_ref<'a>(value: &'a Value, key: &str) -> &'a str {
    value.get(key).and_then(|v| v.as_str()).unwrap_or("")
}

// -------------------------------------------------------------- buckets ---
#[derive(Clone, Default)]
struct Bucket {
    input: u64,
    cached: u64,
    output: u64,
    reasoning: u64,
    total: u64,
    requests: u64,
    cost_usd: f64,
}

#[derive(Clone, Default)]
struct Usage {
    input: u64,
    cached: u64,
    output: u64,
    reasoning: u64,
    total: u64,
    requests: u64,
    cost_usd: f64,
}

impl Usage {
    fn effective_total(&self) -> u64 {
        if self.total > 0 { self.total } else { self.input + self.output }
    }
    fn to_json(&self) -> Value {
        json!({
            "input": self.input, "cached": self.cached, "output": self.output,
            "reasoning": self.reasoning, "total": self.total,
            "requests": self.requests, "cost_usd": self.cost_usd,
        })
    }
    fn add(&mut self, other: &Usage) {
        self.input += other.input;
        self.cached += other.cached;
        self.output += other.output;
        self.reasoning += other.reasoning;
        self.total += other.total;
        self.requests += other.requests;
        self.cost_usd += other.cost_usd;
    }
    fn from_json(v: &Value) -> Usage {
        Usage {
            input: num(v.get("input")),
            cached: num(v.get("cached")),
            output: num(v.get("output")),
            reasoning: num(v.get("reasoning")),
            total: num(v.get("total")),
            requests: num(v.get("requests")),
            cost_usd: v.get("cost_usd").and_then(|x| x.as_f64()).unwrap_or(0.0),
        }
    }
}

impl Bucket {
    fn fill(&mut self, usage: &Usage, total: u64) {
        self.input += usage.input;
        self.cached += usage.cached;
        self.output += usage.output;
        self.reasoning += usage.reasoning;
        self.total += total;
        self.requests += usage.requests;
        self.cost_usd += usage.cost_usd;
    }
    fn add_bucket(&mut self, other: &Bucket) {
        self.input += other.input;
        self.cached += other.cached;
        self.output += other.output;
        self.reasoning += other.reasoning;
        self.total += other.total;
        self.requests += other.requests;
        self.cost_usd += other.cost_usd;
    }
    fn to_json(&self) -> Value {
        json!({
            "input": self.input, "cached": self.cached, "output": self.output,
            "reasoning": self.reasoning, "total": self.total,
            "requests": self.requests,
            "cost_usd": (self.cost_usd * 10000.0).round() / 10000.0,
        })
    }
}

fn periods_json(periods: &[Bucket; 3]) -> Value {
    let mut map = Map::new();
    for (i, name) in PERIODS.iter().enumerate() {
        map.insert(name.to_string(), periods[i].to_json());
    }
    Value::Object(map)
}

#[derive(Clone)]
struct Entry {
    key: String,
    label: String,
    detail: String,
    provider: String,
    provider_id: String,
    periods: [Bucket; 3],
    last_event: Option<i64>,
}

impl Entry {
    fn to_json(&self, grand_30d: u64) -> Value {
        let share = if grand_30d > 0 {
            (1000.0 * self.periods[2].total as f64 / grand_30d as f64).round() / 10.0
        } else {
            0.0
        };
        json!({
            "key": self.key, "label": self.label, "detail": self.detail,
            "provider": self.provider, "provider_id": self.provider_id,
            "periods": periods_json(&self.periods),
            "last_event": self.last_event.map(format_local),
            "share_30d_percent": share,
        })
    }
}

struct Provider {
    id: String,
    name: String,
    source: String,
    status: String,
    note: String,
    plan: String,
    rate_limits: Vec<Value>,
    last_event: Option<i64>,
    buckets: [Bucket; 3],
    breakdowns: [BTreeMap<String, Entry>; 3],
}

impl Provider {
    fn new(id: &str, name: &str, source: &str) -> Provider {
        Provider {
            id: id.into(), name: name.into(), source: source.into(),
            status: "no_data".into(), note: String::new(), plan: String::new(),
            rate_limits: Vec::new(), last_event: None,
            buckets: Default::default(), breakdowns: Default::default(),
        }
    }

    fn breakdown(&mut self, kind: usize, key: &str, label: &str, detail: &str,
                 age: i64, usage: &Usage, total: u64, when: i64) {
        if key.is_empty() {
            return;
        }
        if !self.breakdowns[kind].contains_key(key) {
            // (contains+insert only on first sight of a key; the common
            // path below is one get_mut.)
            self.breakdowns[kind].insert(key.to_string(), Entry {
                key: key.to_string(),
                label: if label.is_empty() { key.to_string() } else { label.to_string() },
                detail: detail.to_string(),
                provider: self.name.clone(),
                provider_id: self.id.clone(),
                periods: Default::default(),
                last_event: None,
            });
        }
        let entry = self.breakdowns[kind].get_mut(key).unwrap();
        if !label.is_empty() && entry.label == entry.key {
            entry.label = label.to_string();
        }
        if !detail.is_empty() && entry.detail.is_empty() {
            entry.detail = detail.to_string();
        }
        for (i, limit) in PERIOD_LIMITS.iter().enumerate() {
            if age <= *limit {
                entry.periods[i].fill(usage, total);
            }
        }
        if entry.last_event.map(|t| when > t).unwrap_or(true) {
            entry.last_event = Some(when);
        }
    }

    fn add(&mut self, when: Option<i64>, usage: &Usage, model: &str,
           place: &str, session: &str, session_label: &str) {
        let when = when.unwrap_or_else(now_epoch);
        let age = (today_days() - local_days(when)).max(0);
        if age > 29 {
            return;
        }
        let total = usage.effective_total();
        if total == 0 && usage.requests == 0 && usage.cost_usd == 0.0 {
            return;
        }
        for (i, limit) in PERIOD_LIMITS.iter().enumerate() {
            if age <= *limit {
                self.buckets[i].fill(usage, total);
            }
        }
        let place_label: std::borrow::Cow<str> = if place.starts_with('/') {
            Path::new(place).file_name()
                .map(|s| s.to_string_lossy())
                .unwrap_or_else(|| std::borrow::Cow::Borrowed(place))
        } else {
            std::borrow::Cow::Borrowed(place)
        };
        let place_detail = if place.starts_with('/') { place } else { "" };
        self.breakdown(0, model, model, "", age, usage, total, when);
        self.breakdown(1, place, &place_label, place_detail, age, usage, total, when);
        let label = if session_label.is_empty() {
            session.get(..12).unwrap_or(session)
        } else {
            session_label
        };
        self.breakdown(2, session, label, place, age, usage, total, when);
        if self.last_event.map(|t| when > t).unwrap_or(true) {
            self.last_event = Some(when);
        }
        if self.status != "ok" {
            self.status = "ok".into();
        }
    }

    fn ranking(&self, kind: usize, limit: usize) -> Vec<Value> {
        let mut entries: Vec<&Entry> = self.breakdowns[kind].values().collect();
        entries.sort_by(|a, b| b.periods[2].total.cmp(&a.periods[2].total));
        entries.into_iter().take(limit)
            .map(|e| e.to_json(self.buckets[2].total)).collect()
    }

    fn to_json(&self) -> Value {
        json!({
            "id": self.id, "name": self.name, "source": self.source,
            "status": self.status, "note": self.note, "plan": self.plan,
            "rate_limits": self.rate_limits,
            "last_event": self.last_event.map(format_local),
            "periods": periods_json(&self.buckets),
            "models": self.ranking(0, 10),
            "places": self.ranking(1, 10),
            "sessions": self.ranking(2, 10),
        })
    }
}

// ----------------------------------------------------------- file cache ---
struct FileCache {
    enabled: bool,
    path: PathBuf,
    data: Map<String, Value>,
    dirty: bool,
    scratch: Value,
}

/// Merge events that share day/model/place/session into one summed event.
/// A busy session file otherwise replays (and the cache stores) one event
/// per request on every poll; totals, rankings and last_event are unchanged
/// because Provider::add buckets by local day.
fn aggregate_events(result: Value) -> Value {
    let Value::Object(mut obj) = result else { return result };
    let Some(Value::Array(events)) = obj.remove("events") else {
        return Value::Object(obj);
    };

    let mut order: Vec<(i64, String, String, String, String)> = Vec::new();
    let mut merged: HashMap<(i64, String, String, String, String), (Option<i64>, Usage)> =
        HashMap::new();
    for item in &events {
        let ts = item.get("ts").and_then(|v| v.as_i64());
        let key = (
            ts.map(local_days).unwrap_or(i64::MIN),
            str_ref(item, "model").to_string(),
            str_ref(item, "place").to_string(),
            str_ref(item, "session").to_string(),
            str_ref(item, "session_label").to_string(),
        );
        let usage = Usage::from_json(item.get("usage").unwrap_or(&Value::Null));
        match merged.get_mut(&key) {
            Some((best_ts, total)) => {
                if ts > *best_ts {
                    *best_ts = ts;
                }
                total.add(&usage);
            }
            None => {
                order.push(key.clone());
                merged.insert(key, (ts, usage));
            }
        }
    }
    // Compact cache encoding: [ts, input, cached, output, reasoning,
    // total, requests, cost, model, place, session, label] with the
    // four strings interned per file. Object events repeated every key
    // name and string per event; the cache file is re-parsed on every
    // poll, so its size is the poll latency.
    let mut strings: Vec<Value> = Vec::new();
    let mut string_ids: HashMap<String, usize> = HashMap::new();
    let mut intern = |text: &str, strings: &mut Vec<Value>| -> usize {
        if let Some(id) = string_ids.get(text) {
            return *id;
        }
        let id = strings.len();
        string_ids.insert(text.to_string(), id);
        strings.push(json!(text));
        id
    };
    let mut events: Vec<Value> = Vec::with_capacity(order.len());
    for key in order {
        let (ts, usage) = &merged[&key];
        let model = intern(&key.1, &mut strings);
        let place = intern(&key.2, &mut strings);
        let session = intern(&key.3, &mut strings);
        let label = intern(&key.4, &mut strings);
        events.push(json!([
            ts, usage.input, usage.cached, usage.output, usage.reasoning,
            usage.total, usage.requests, usage.cost_usd,
            model, place, session, label
        ]));
    }
    obj.insert("events2".into(), Value::Array(events));
    obj.insert("strings".into(), Value::Array(strings));
    Value::Object(obj)
}

impl FileCache {
    fn new(enabled: bool) -> FileCache {
        let path = cache_dir().join("local-files.json");
        let mut data = Map::new();
        if enabled {
            if let Ok(text) = std::fs::read_to_string(&path) {
                if let Ok(Value::Object(mut v)) = serde_json::from_str::<Value>(&text) {
                    if v.get("version").and_then(|x| x.as_u64()) == Some(CACHE_VERSION) {
                        if let Some(Value::Object(files)) = v.remove("files") {
                            data = files;
                        }
                    }
                }
            }
        }
        FileCache { enabled, path, data, dirty: false, scratch: Value::Null }
    }

    fn get<F: FnOnce(&Path) -> Value>(&mut self, path: &Path, parser: F) -> &Value {
        let (mtime, size) = match std::fs::metadata(path) {
            Ok(m) => (
                m.modified().ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_secs() as i64).unwrap_or(0),
                m.len(),
            ),
            Err(_) => (0, 0),
        };
        let key = path.to_string_lossy().to_string();
        if self.enabled {
            let hit = self.data.get(&key).map_or(false, |entry| {
                entry.get("mtime").and_then(|v| v.as_i64()) == Some(mtime)
                    && entry.get("size").and_then(|v| v.as_u64()) == Some(size)
                    && entry.get("result").is_some()
            });
            if hit {
                return &self.data[&key]["result"];
            }
            let result = aggregate_events(parser(path));
            self.data.insert(
                key.clone(),
                json!({"mtime": mtime, "size": size, "result": result}),
            );
            self.dirty = true;
            return &self.data[&key]["result"];
        }
        self.scratch = aggregate_events(parser(path));
        &self.scratch
    }

    /// Like `get`, but keyed by an opaque stamp (e.g. DB + WAL mtime/size)
    /// instead of a single file's metadata.
    fn get_stamped<F: FnOnce() -> Value>(&mut self, key: &str, stamp: &str, parser: F) -> &Value {
        if self.enabled {
            let hit = self.data.get(key).map_or(false, |entry| {
                entry.get("stamp").and_then(|v| v.as_str()) == Some(stamp)
                    && entry.get("result").is_some()
            });
            if hit {
                return &self.data[key]["result"];
            }
            let result = aggregate_events(parser());
            self.data.insert(
                key.to_string(),
                json!({"stamp": stamp, "result": result}),
            );
            self.dirty = true;
            return &self.data[key]["result"];
        }
        self.scratch = aggregate_events(parser());
        &self.scratch
    }

    fn save(&mut self, keep: &HashSet<String>) {
        if !self.enabled || !self.dirty {
            return;
        }
        self.data.retain(|k, _| keep.contains(k));
        if let Some(parent) = self.path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        // Serialize by reference; json! would clone the whole cache map.
        let payload = format!(
            "{{\"version\":{},\"files\":{}}}",
            CACHE_VERSION,
            serde_json::to_string(&self.data).unwrap_or_else(|_| "{}".into())
        );
        let tmp = self.path.with_extension("tmp");
        if std::fs::write(&tmp, payload).is_ok() {
            let _ = std::fs::rename(&tmp, &self.path);
        }
    }
}

fn walk_recent(root: &Path, days: i64, filter: &dyn Fn(&Path) -> bool) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let cutoff = now_epoch() - days * 86_400;
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let entries = match std::fs::read_dir(&dir) {
            Ok(e) => e,
            Err(_) => continue,
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let is_dir = entry
                .file_type()
                .map(|ft| ft.is_dir())
                .unwrap_or(false);
            if is_dir {
                stack.push(path);
            } else if filter(&path) {
                let recent = entry.metadata()
                    .and_then(|m| m.modified()).ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_secs() as i64 >= cutoff)
                    .unwrap_or(false);
                if recent {
                    out.push(path);
                }
            }
        }
    }
    out.sort();
    out
}

fn make_event(when: Option<i64>, usage: &Usage, model: &str, place: &str,
              session: &str, session_label: &str) -> Value {
    json!({
        "ts": when, "usage": usage.to_json(), "model": model,
        "place": place, "session": session, "session_label": session_label,
    })
}

fn replay(provider: &mut Provider, result: &Value) {
    if let Some(events) = result.get("events2").and_then(|v| v.as_array()) {
        let strings = result.get("strings").and_then(|v| v.as_array());
        let text = |idx: Option<&Value>| -> &str {
            idx.and_then(|v| v.as_u64())
                .and_then(|i| strings.and_then(|list| list.get(i as usize)))
                .and_then(|v| v.as_str())
                .unwrap_or("")
        };
        for item in events {
            let Some(row) = item.as_array() else { continue };
            let usage = Usage {
                input: num(row.get(1)),
                cached: num(row.get(2)),
                output: num(row.get(3)),
                reasoning: num(row.get(4)),
                total: num(row.get(5)),
                requests: num(row.get(6)),
                cost_usd: row.get(7).and_then(|v| v.as_f64()).unwrap_or(0.0),
            };
            provider.add(
                row.first().and_then(|v| v.as_i64()),
                &usage,
                text(row.get(8)),
                text(row.get(9)),
                text(row.get(10)),
                text(row.get(11)),
            );
        }
    } else if let Some(events) = result.get("events").and_then(|v| v.as_array()) {
        for item in events {
            let usage = Usage::from_json(item.get("usage").unwrap_or(&Value::Null));
            provider.add(
                item.get("ts").and_then(|v| v.as_i64()),
                &usage,
                str_ref(item, "model"),
                str_ref(item, "place"),
                str_ref(item, "session"),
                str_ref(item, "session_label"),
            );
        }
    }
    let plan = str_field(result, "plan");
    if !plan.is_empty() {
        provider.plan = plan;
    }
}

// ------------------------------------------------------------- Codex ------
fn usage_from_codex(raw: &Value) -> Usage {
    Usage {
        input: num(raw.get("input_tokens")),
        cached: num(raw.get("cached_input_tokens")),
        output: num(raw.get("output_tokens")),
        reasoning: num(raw.get("reasoning_output_tokens")),
        total: num(raw.get("total_tokens")),
        requests: 1,
        cost_usd: 0.0,
    }
}

fn parse_codex_file(path: &Path) -> Value {
    let mut records: Vec<Value> = Vec::new();
    let mut snapshots: Vec<(Option<i64>, String, String, String, Value)> = Vec::new();
    // Only the newest snapshot is ever used; storing every token_count
    // rate_limits blob made the on-disk cache (re-parsed every poll)
    // several times larger than the usage events themselves.
    let mut rate_limits: Vec<Value> = Vec::new();
    let mut plan = String::new();
    let mut model = String::new();
    let mut cwd = String::new();
    let mut session_id = String::new();
    let mut seen: HashSet<String> = HashSet::new();
    let file = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(_) => return json!({"events": [], "rate_limits": [], "plan": ""}),
    };
    for line in BufReader::new(file).lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => continue,
        };
        if !(line.contains("token_count")
            || line.contains("token_usage_record")
            || line.contains("turn_context")
            || line.contains("session_meta"))
        {
            continue;
        }
        let row: Value = match serde_json::from_str(&line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let payload = row.get("payload").cloned().unwrap_or(Value::Null);
        let when = row.get("timestamp").and_then(parse_ts);
        match str_field(&row, "type").as_str() {
            "session_meta" => {
                let c = str_field(&payload, "cwd");
                if !c.is_empty() {
                    cwd = c;
                }
                let id = str_field(&payload, "id");
                let sid = str_field(&payload, "session_id");
                if !id.is_empty() {
                    session_id = id;
                } else if !sid.is_empty() {
                    session_id = sid;
                }
            }
            "turn_context" => {
                let m = str_field(&payload, "model");
                if !m.is_empty() {
                    model = m;
                }
                let c = str_field(&payload, "cwd");
                if !c.is_empty() {
                    cwd = c;
                }
            }
            "token_usage_record" => {
                let raw = payload.get("usage").cloned().unwrap_or_else(|| payload.clone());
                let response_id = str_field(&payload, "response_id");
                if !response_id.is_empty() && !seen.insert(response_id) {
                    continue;
                }
                let m = str_field(&payload, "model");
                let m = if m.is_empty() { model.clone() } else { m };
                records.push(make_event(
                    when,
                    &usage_from_codex(&raw),
                    &m,
                    &cwd,
                    &session_id,
                    "",
                ));
            }
            _ => {
                if str_field(&payload, "type") == "token_count" {
                    if let Some(limits) = payload.get("rate_limits") {
                        if limits.is_object() {
                            let p = str_field(limits, "plan_type");
                            if !p.is_empty() {
                                plan = p;
                            }
                            rate_limits.clear();
                            rate_limits.push(json!({"ts": when, "limits": limits}));
                        }
                    }
                    if let Some(total) = payload
                        .get("info")
                        .and_then(|i| i.get("total_token_usage"))
                    {
                        snapshots.push((
                            when,
                            model.clone(),
                            cwd.clone(),
                            session_id.clone(),
                            total.clone(),
                        ));
                    }
                }
            }
        }
    }
    let events = if !records.is_empty() {
        records
    } else {
        // Cumulative snapshots: attribute deltas, never sum snapshots.
        let mut events = Vec::new();
        let mut previous: Option<Value> = None;
        for (when, model, place, session, usage_raw) in snapshots {
            let current = usage_from_codex(&usage_raw);
            let delta = match &previous {
                None => current.clone(),
                Some(prev) => {
                    let p = usage_from_codex(prev);
                    if current.total < p.total {
                        current.clone()
                    } else {
                        Usage {
                            input: current.input.saturating_sub(p.input),
                            cached: current.cached.saturating_sub(p.cached),
                            output: current.output.saturating_sub(p.output),
                            reasoning: current.reasoning.saturating_sub(p.reasoning),
                            total: current.total - p.total,
                            requests: 1,
                            cost_usd: 0.0,
                        }
                    }
                }
            };
            previous = Some(usage_raw);
            events.push(make_event(when, &delta, &model, &place, &session, ""));
        }
        events
    };
    json!({"events": events, "rate_limits": rate_limits, "plan": plan})
}

fn collect_codex(cache: &mut FileCache, keep: &mut HashSet<String>) -> Provider {
    let mut provider = Provider::new("codex", "Codex", "本機 Codex CLI 紀錄");
    let codex_home = std::env::var("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| home_dir().join(".codex"));
    let filter = |p: &Path| {
        p.file_name()
            .map(|n| {
                let n = n.to_string_lossy();
                n.starts_with("rollout-") && n.ends_with(".jsonl")
            })
            .unwrap_or(false)
    };
    let mut files = walk_recent(&codex_home.join("sessions"), 35, &filter);
    files.extend(walk_recent(&codex_home.join("archived_sessions"), 35, &filter));
    let mut latest: Option<Value> = None;
    for path in files {
        keep.insert(path.to_string_lossy().to_string());
        let result = cache.get(&path, parse_codex_file);
        replay(&mut provider, result);
        if let Some(limits) = result.get("rate_limits").and_then(|v| v.as_array()) {
            for item in limits {
                let ts = item.get("ts").and_then(|v| v.as_i64()).unwrap_or(0);
                let best = latest
                    .as_ref()
                    .and_then(|l| l.get("ts"))
                    .and_then(|v| v.as_i64())
                    .unwrap_or(i64::MIN);
                if ts >= best {
                    latest = Some(item.clone());
                }
            }
        }
    }
    if let Some(item) = latest {
        if let Some(limits) = item.get("limits") {
            for (key, fallback) in [("primary", "5 小時"), ("secondary", "每週")] {
                if let Some(window) = limits.get(key) {
                    if !window.is_object() {
                        continue;
                    }
                    let minutes = num(window.get("window_minutes"));
                    let label = if minutes > 0 && minutes <= 360 {
                        format!("{} 小時", (minutes as f64 / 60.0).round() as u64)
                    } else if minutes > 0 {
                        format!("{} 天", (minutes as f64 / 1440.0).round() as u64)
                    } else {
                        fallback.to_string()
                    };
                    // A snapshot whose reset time already passed is
                    // stale history, not current quota: showing it
                    // locks the card at the old reset (100%, "0 min
                    // left") whenever the live API is unreachable.
                    // Drop expired windows; live data replaces the
                    // rest when it arrives.
                    let snapshot_ts = item.get("ts")
                        .and_then(|v| v.as_i64()).unwrap_or(0);
                    let resets_epoch = window.get("resets_at")
                        .and_then(parse_ts)
                        .or_else(|| window.get("resets_in_seconds")
                            .and_then(|v| v.as_i64())
                            .map(|secs| snapshot_ts + secs));
                    if resets_epoch.map_or(false, |r| r <= now_epoch()) {
                        continue;
                    }
                    provider.rate_limits.push(json!({
                        "label": label,
                        "used_percent": window.get("used_percent")
                            .and_then(|v| v.as_f64()).unwrap_or(0.0),
                        "window_minutes": minutes,
                        "resets_at": resets_epoch.map(format_local),
                        "source": "session",
                        "snapshot_at": if snapshot_ts > 0 {
                            json!(format_local(snapshot_ts))
                        } else { Value::Null },
                    }));
                }
            }
            if provider.plan.is_empty() {
                provider.plan = str_field(limits, "plan_type");
            }
        }
    }
    if provider.status != "ok" {
        provider.note = "近 30 天沒有 Codex CLI session 紀錄".into();
    }
    provider
}

// -------------------------------------------------------- Claude Code -----
fn parse_claude_file(path: &Path) -> Value {
    let mut events = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let file = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(_) => return json!({"events": [], "rate_limits": [], "plan": ""}),
    };
    for line in BufReader::new(file).lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => continue,
        };
        if !line.contains("\"usage\"") {
            continue;
        }
        let row: Value = match serde_json::from_str(&line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let message = match row.get("message") {
            Some(m) => m.clone(),
            None => continue,
        };
        let usage_raw = match message.get("usage") {
            Some(u) if u.is_object() => u.clone(),
            _ => continue,
        };
        let dedup = format!(
            "{}:{}",
            str_field(&message, "id"),
            str_field(&row, "requestId")
        );
        if dedup != ":" && !seen.insert(dedup) {
            continue;
        }
        let cache_read = num(usage_raw.get("cache_read_input_tokens"));
        let cache_write = num(usage_raw.get("cache_creation_input_tokens"));
        let input = num(usage_raw.get("input_tokens")) + cache_read + cache_write;
        let output = num(usage_raw.get("output_tokens"));
        let usage = Usage {
            input,
            cached: cache_read,
            output,
            reasoning: 0,
            total: input + output,
            requests: 1,
            cost_usd: 0.0,
        };
        events.push(make_event(
            row.get("timestamp").and_then(parse_ts),
            &usage,
            &str_field(&message, "model"),
            &str_field(&row, "cwd"),
            &str_field(&row, "sessionId"),
            "",
        ));
    }
    json!({"events": events, "rate_limits": [], "plan": ""})
}

fn collect_claude(cache: &mut FileCache, keep: &mut HashSet<String>) -> Provider {
    let mut provider = Provider::new("claude", "Claude Code", "本機 Claude Code 紀錄");
    let root = std::env::var("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| home_dir().join(".claude"));
    let files = walk_recent(&root.join("projects"), 35, &|p: &Path| {
        p.extension().map(|e| e == "jsonl").unwrap_or(false)
    });
    for path in files {
        keep.insert(path.to_string_lossy().to_string());
        let result = cache.get(&path, parse_claude_file);
        replay(&mut provider, result);
    }
    if provider.status != "ok" {
        provider.note = "近 30 天沒有 Claude Code 紀錄".into();
    }
    provider
}

// ------------------------------------------------------------ Gemini ------
fn parse_gemini_file(path: &Path, project_map: &HashMap<String, String>) -> Value {
    let mut events = Vec::new();
    let text = match std::fs::read_to_string(path) {
        Ok(t) => t,
        Err(_) => return json!({"events": [], "rate_limits": [], "plan": ""}),
    };
    let data: Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(_) => return json!({"events": [], "rate_limits": [], "plan": ""}),
    };
    let project_name = if path.parent().and_then(|p| p.file_name())
        .map(|n| n == "chats").unwrap_or(false)
    {
        path.parent().and_then(|p| p.parent())
            .and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default()
    } else {
        path.parent().and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default()
    };
    let place = project_map
        .get(&project_name)
        .cloned()
        .unwrap_or(project_name);
    let session_id = {
        let sid = str_field(&data, "sessionId");
        if sid.is_empty() {
            path.file_stem().map(|s| s.to_string_lossy().to_string())
                .unwrap_or_default()
        } else {
            sid
        }
    };
    if let Some(messages) = data.get("messages").and_then(|v| v.as_array()) {
        for message in messages {
            let when = message.get("timestamp").and_then(parse_ts);
            let model = str_field(message, "model");
            if let Some(tokens) = message.get("tokens") {
                if tokens.is_object() {
                    let input = num(tokens.get("input"));
                    let output = num(tokens.get("output"));
                    let total = num(tokens.get("total"));
                    let usage = Usage {
                        input,
                        cached: num(tokens.get("cached")),
                        output,
                        reasoning: num(tokens.get("thoughts")),
                        total: if total > 0 { total } else { input + output },
                        requests: 1,
                        cost_usd: 0.0,
                    };
                    events.push(make_event(when, &usage, &model, &place, &session_id, ""));
                    continue;
                }
            }
            if let Some(meta) = message.get("usageMetadata") {
                if meta.is_object() {
                    let usage = Usage {
                        input: num(meta.get("promptTokenCount")),
                        cached: num(meta.get("cachedContentTokenCount")),
                        output: num(meta.get("candidatesTokenCount")),
                        reasoning: num(meta.get("thoughtsTokenCount")),
                        total: num(meta.get("totalTokenCount")),
                        requests: 1,
                        cost_usd: 0.0,
                    };
                    events.push(make_event(when, &usage, &model, &place, &session_id, ""));
                }
            }
        }
    }
    json!({"events": events, "rate_limits": [], "plan": ""})
}

fn collect_gemini(
    cache: &mut FileCache,
    keep: &mut HashSet<String>,
    config: &Map<String, Value>,
) -> Provider {
    let mut provider = Provider::new("gemini", "Gemini", "本機 Gemini CLI 紀錄");
    let root = home_dir().join(".gemini");
    let files: Vec<PathBuf> = walk_recent(&root.join("tmp"), 35, &|p: &Path| {
        p.extension().map(|e| e == "json").unwrap_or(false)
    })
    .into_iter()
    .filter(|p| {
        p.components().any(|c| c.as_os_str() == "chats")
            || p.file_name()
                .map(|n| n.to_string_lossy().starts_with("session"))
                .unwrap_or(false)
    })
    .collect();
    let mut project_map: HashMap<String, String> = HashMap::new();
    if let Ok(text) = std::fs::read_to_string(root.join("projects.json")) {
        if let Ok(v) = serde_json::from_str::<Value>(&text) {
            let mapping = v.get("projects").cloned().unwrap_or(v);
            if let Some(obj) = mapping.as_object() {
                for (path, name) in obj {
                    if let Some(name) = name.as_str() {
                        project_map.insert(name.to_string(), path.clone());
                    }
                }
            }
        }
    }
    for path in files {
        keep.insert(path.to_string_lossy().to_string());
        let result = cache.get(&path, |p| parse_gemini_file(p, &project_map));
        replay(&mut provider, result);
    }
    let has_key = !cfg_value(config, "gemini_api_key", &["GEMINI_API_KEY", "GOOGLE_API_KEY"]).is_empty();
    if provider.status != "ok" {
        provider.note = if has_key {
            "Gemini API 沒有以 API key 查詢用量的端點；此處只統計 Gemini CLI 本機紀錄".into()
        } else {
            "近 30 天沒有 Gemini CLI 紀錄".into()
        };
    } else if has_key {
        provider.note = "只含 Gemini CLI 本機紀錄（API 無用量查詢端點）".into();
    }
    provider
}

// ---------------------------------------------------------- OpenCode ------
fn opencode_usage(message: &Value) -> Option<Usage> {
    let tokens = message.get("tokens")?;
    if !tokens.is_object() {
        return None;
    }
    let cache = tokens.get("cache").cloned().unwrap_or(Value::Null);
    let input = num(tokens.get("input"))
        + num(cache.get("read"))
        + num(cache.get("write"));
    let output = num(tokens.get("output")) + num(tokens.get("reasoning"));
    Some(Usage {
        input,
        cached: num(cache.get("read")),
        output,
        reasoning: num(tokens.get("reasoning")),
        total: input + output,
        requests: 1,
        cost_usd: message.get("cost").and_then(|v| v.as_f64()).unwrap_or(0.0),
    })
}

fn opencode_label(message: &Value) -> String {
    let provider = str_field(message, "providerID");
    let model = str_field(message, "modelID");
    match (provider.is_empty(), model.is_empty()) {
        (false, false) => format!("{provider}/{model}"),
        (false, true) => provider,
        (true, false) => model,
        (true, true) => String::new(),
    }
}

fn sqlite_json(db: &Path, query: &str) -> Option<Vec<Value>> {
    let out = Command::new("sqlite3")
        .args(["-readonly", "-json"])
        .arg(db)
        .arg(query)
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&out.stdout);
    if text.trim().is_empty() {
        return Some(Vec::new());
    }
    serde_json::from_str::<Vec<Value>>(&text).ok()
}

/// Query the OpenCode DB once and return replayable events. The caller
/// caches this by DB/WAL stamp, so an idle OpenCode costs no sqlite3
/// spawns or row parsing on the 15s poll.
fn parse_opencode_db(db_path: &Path) -> Value {
    let mut events: Vec<Value> = Vec::new();
    // One sqlite3 spawn for every schema probe (was one per table).
    let mut columns: HashMap<String, HashSet<String>> = HashMap::new();
    if let Some(rows) = sqlite_json(
        db_path,
        "SELECT 'session_message' AS t, name FROM pragma_table_info('session_message') \
         UNION ALL SELECT 'session_v2', name FROM pragma_table_info('session_v2') \
         UNION ALL SELECT 'message', name FROM pragma_table_info('message') \
         UNION ALL SELECT 'session', name FROM pragma_table_info('session') \
         UNION ALL SELECT 'project', name FROM pragma_table_info('project');",
    ) {
        for row in &rows {
            columns
                .entry(str_ref(row, "t").to_string())
                .or_default()
                .insert(str_ref(row, "name").to_string());
        }
    }
    let cols = |table: &str| columns.get(table).cloned().unwrap_or_default();
    let cutoff_ms = (now_epoch() - 35 * 86_400) * 1000;

    // OpenCode v2 schema: session_message + session_v2
    if cols("session_message").contains("data") && !cols("session_v2").is_empty() {
        let query = format!(
            "SELECT m.time_created AS ts, m.session_id AS session_id, \
             COALESCE(s.directory, '') AS place, COALESCE(s.title, '') AS title, \
             COALESCE(json_extract(m.data, '$.model.id'), \
                      json_extract(s.model, '$.id'), '') AS model, \
             COALESCE(json_extract(m.data, '$.model.providerID'), \
                      json_extract(s.model, '$.providerID'), '') AS provider_id, \
             COALESCE(json_extract(m.data, '$.tokens.input'), 0) AS input, \
             COALESCE(json_extract(m.data, '$.tokens.output'), 0) AS output, \
             COALESCE(json_extract(m.data, '$.tokens.reasoning'), 0) AS reasoning, \
             COALESCE(json_extract(m.data, '$.tokens.cache.read'), 0) AS cache_read, \
             COALESCE(json_extract(m.data, '$.tokens.cache.write'), 0) AS cache_write, \
             COALESCE(json_extract(m.data, '$.cost'), 0) AS cost \
             FROM session_message m \
             LEFT JOIN session_v2 s ON s.id = m.session_id \
             WHERE m.type = 'assistant' AND m.time_created >= {cutoff_ms} \
               AND json_extract(m.data, '$.tokens') IS NOT NULL;"
        );
        if let Some(rows) = sqlite_json(db_path, &query) {
            for row in &rows {
                let cache_read = num(row.get("cache_read"));
                let input = num(row.get("input"))
                    + cache_read
                    + num(row.get("cache_write"));
                let output = num(row.get("output")) + num(row.get("reasoning"));
                if input + output == 0 {
                    continue;
                }
                let usage = Usage {
                    input,
                    cached: cache_read,
                    output,
                    reasoning: num(row.get("reasoning")),
                    total: input + output,
                    requests: 1,
                    cost_usd: row.get("cost").and_then(|v| v.as_f64()).unwrap_or(0.0),
                };
                let provider_id = str_ref(row, "provider_id");
                let model = str_ref(row, "model");
                let label = match (provider_id.is_empty(), model.is_empty()) {
                    (false, false) => format!("{provider_id}/{model}"),
                    (false, true) => provider_id.to_string(),
                    (true, false) => model.to_string(),
                    (true, true) => "unknown".to_string(),
                };
                let title: String = str_ref(row, "title").chars().take(60).collect();
                events.push(make_event(
                    row.get("ts").and_then(parse_ts),
                    &usage,
                    &label,
                    str_ref(row, "place"),
                    str_ref(row, "session_id"),
                    &title,
                ));
            }
            return json!({"events": events, "rate_limits": [], "plan": "", "used": true});
        }
    }

    // Legacy schema: message (+ session / project)
    let msg_cols = cols("message");
    if msg_cols.contains("data") {
        let ses_cols = cols("session");
        let proj_cols = cols("project");
        let mut place_expr = "''".to_string();
        let mut title_expr = "''".to_string();
        let mut join = String::new();
        if msg_cols.contains("session_id") && !ses_cols.is_empty() {
            join.push_str("LEFT JOIN session s ON s.id = m.session_id ");
            if ses_cols.contains("directory") {
                place_expr = "COALESCE(s.directory, '')".into();
            }
            if ses_cols.contains("title") {
                title_expr = "COALESCE(s.title, '')".into();
            }
            if ses_cols.contains("project_id") && proj_cols.contains("worktree") {
                join.push_str("LEFT JOIN project pr ON pr.id = s.project_id ");
                place_expr = if ses_cols.contains("directory") {
                    "COALESCE(NULLIF(s.directory, ''), pr.worktree, '')".into()
                } else {
                    "COALESCE(pr.worktree, '')".into()
                };
            }
        }
        let query = format!(
            "SELECT m.data AS data, {place_expr} AS place, {title_expr} AS title \
             FROM message m {join}WHERE m.time_created >= {cutoff_ms};"
        );
        if let Some(rows) = sqlite_json(db_path, &query) {
            for row in &rows {
                let message: Value = match serde_json::from_str(str_ref(row, "data")) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                if let Some(usage) = opencode_usage(&message) {
                    let when = message
                        .get("time")
                        .and_then(|t| t.get("created"))
                        .and_then(parse_ts);
                    let title: String = str_ref(row, "title").chars().take(60).collect();
                    events.push(make_event(
                        when,
                        &usage,
                        &opencode_label(&message),
                        str_ref(row, "place"),
                        str_ref(&message, "sessionID"),
                        &title,
                    ));
                }
            }
            return json!({"events": events, "rate_limits": [], "plan": "", "used": true});
        }
    }
    json!({"events": [], "rate_limits": [], "plan": "", "used": false})
}

fn collect_opencode(cache: &mut FileCache, keep: &mut HashSet<String>) -> Provider {
    let mut provider = Provider::new("opencode", "OpenCode", "本機 OpenCode 紀錄");
    let base = match std::env::var("XDG_DATA_HOME") {
        Ok(v) if !v.is_empty() => PathBuf::from(v),
        _ => home_dir().join(".local").join("share"),
    };
    let root = base.join("opencode");
    let db_path = root.join("opencode.db");
    let mut used_db = false;
    if db_path.is_file() {
        // Stamp covers the DB plus WAL/SHM sidecars: writes land in the
        // WAL first, so the main file alone can look unchanged.
        let stamp_of = |path: &Path| -> String {
            match std::fs::metadata(path) {
                Ok(m) => {
                    let nanos = m
                        .modified()
                        .ok()
                        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                        .map(|d| d.as_nanos())
                        .unwrap_or(0);
                    format!("{nanos}:{}", m.len())
                }
                Err(_) => "0:0".to_string(),
            }
        };
        let stamp = format!(
            "{}|{}|{}",
            stamp_of(&db_path),
            stamp_of(&root.join("opencode.db-wal")),
            stamp_of(&root.join("opencode.db-shm"))
        );
        let key = format!("opencode-db:{}", db_path.to_string_lossy());
        keep.insert(key.clone());
        let result = cache.get_stamped(&key, &stamp, || parse_opencode_db(&db_path));
        if result.get("used").and_then(|v| v.as_bool()) == Some(true) {
            replay(&mut provider, result);
            used_db = true;
        }
    }
    if !used_db {
        let mut session_map: HashMap<String, (String, String)> = HashMap::new();
        for ses_path in walk_recent(&root.join("storage").join("session"), 365, &|p: &Path| {
            p.extension().map(|e| e == "json").unwrap_or(false)
        }) {
            if let Ok(text) = std::fs::read_to_string(&ses_path) {
                if let Ok(ses) = serde_json::from_str::<Value>(&text) {
                    let id = str_field(&ses, "id");
                    if !id.is_empty() {
                        session_map.insert(
                            id,
                            (
                                str_field(&ses, "directory"),
                                str_field(&ses, "title").chars().take(60).collect(),
                            ),
                        );
                    }
                }
            }
        }
        let files = walk_recent(
            &root.join("storage").join("message"),
            35,
            &|p: &Path| p.extension().map(|e| e == "json").unwrap_or(false),
        );
        for path in files {
            keep.insert(path.to_string_lossy().to_string());
            let result = cache.get(&path, |p: &Path| {
                let empty = json!({"events": [], "rate_limits": [], "plan": ""});
                let text = match std::fs::read_to_string(p) {
                    Ok(t) => t,
                    Err(_) => return empty,
                };
                let message: Value = match serde_json::from_str(&text) {
                    Ok(v) => v,
                    Err(_) => return empty,
                };
                match opencode_usage(&message) {
                    Some(usage) => {
                        let when = message
                            .get("time")
                            .and_then(|t| t.get("created"))
                            .and_then(parse_ts);
                        let sid = str_field(&message, "sessionID");
                        let (place, title) = session_map
                            .get(&sid)
                            .cloned()
                            .unwrap_or_default();
                        json!({
                            "events": [make_event(
                                when, &usage, &opencode_label(&message),
                                &place, &sid, &title)],
                            "rate_limits": [], "plan": "",
                        })
                    }
                    None => empty,
                }
            });
            replay(&mut provider, result);
        }
    }
    if provider.status != "ok" {
        provider.note = "近 30 天沒有 OpenCode 紀錄".into();
    }
    provider
}

// ------------------------------------------------------- remote APIs ------
fn curl_json(url: &str, headers: &[String]) -> Result<Value, String> {
    // Headers (with keys) go through stdin config, never argv.
    let mut config = format!("url = \"{}\"\nsilent\nconnect-timeout = 3\nmax-time = 6\n", url.replace('"', ""));
    for header in headers {
        config.push_str(&format!(
            "header = \"{}\"\n",
            header.replace('\\', "\\\\").replace('"', "\\\"")
        ));
    }
    config.push_str("write-out = \"\\n%{http_code}\"\n");
    let mut child = Command::new("curl")
        .args(["-K", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "curl unavailable".to_string())?;
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(config.as_bytes());
        // drop closes stdin so curl stops waiting for more config
    }
    let mut stdout = String::new();
    if let Some(mut out) = child.stdout.take() {
        let _ = out.read_to_string(&mut stdout);
    }
    let _ = child.wait();
    let (body, code) = match stdout.rfind('\n') {
        Some(idx) => (&stdout[..idx], stdout[idx + 1..].trim()),
        None => (stdout.as_str(), ""),
    };
    if code != "200" {
        return Err(format!("HTTP {code}"));
    }
    serde_json::from_str(body).map_err(|_| "invalid JSON".to_string())
}

fn api_cache<F: FnOnce() -> Result<Value, String>>(
    name: &str,
    refresh: bool,
    fetch: F,
) -> Result<Value, String> {
    api_cache_ttl(name, refresh, 600, fetch)
}

fn api_cache_ttl<F: FnOnce() -> Result<Value, String>>(
    name: &str,
    refresh: bool,
    ttl: i64,
    fetch: F,
) -> Result<Value, String> {
    let path = cache_dir().join(format!("{name}-api.json"));
    let cached: Option<Value> = std::fs::read_to_string(&path).ok()
        .and_then(|text| serde_json::from_str::<Value>(&text).ok());
    if !refresh {
        if let Some(v) = &cached {
            let fetched = v.get("fetched_at").and_then(|x| x.as_i64()).unwrap_or(0);
            if now_epoch() - fetched < ttl {
                if let Some(data) = v.get("data") {
                    return Ok(data.clone());
                }
            }
            // Recent failure: back off instead of curling every poll.
            // Stale data still wins over an error (and over older
            // session snapshots) while the network is down.
            let error_at = v.get("error_at").and_then(|x| x.as_i64())
                .unwrap_or(fetched);
            if now_epoch() - error_at < 60 {
                if let Some(data) = v.get("data") {
                    return Ok(data.clone());
                }
                if let Some(error) = v.get("error").and_then(|x| x.as_str()) {
                    return Err(error.to_string());
                }
            }
        }
    }
    let _ = std::fs::create_dir_all(cache_dir());
    match fetch() {
        Ok(data) => {
            let payload = json!({"fetched_at": now_epoch(), "data": data});
            let _ = std::fs::write(&path, payload.to_string());
            Ok(data)
        }
        Err(error) => {
            // Preserve stale data; only stamp the failure. The old
            // code overwrote the whole cache with the error, so one
            // transient failure erased the last good quota and the
            // UI fell back to a locked session snapshot.
            let mut payload = cached.unwrap_or_else(|| json!({}));
            if let Some(obj) = payload.as_object_mut() {
                obj.insert("error".into(), json!(error));
                obj.insert("error_at".into(), json!(now_epoch()));
                if !obj.contains_key("fetched_at") {
                    obj.insert("fetched_at".into(), json!(0));
                }
            }
            let _ = std::fs::write(&path, payload.to_string());
            if let Some(data) = payload.get("data") {
                return Ok(data.clone());
            }
            Err(error)
        }
    }
}

/// Write a successful post-token-refresh query into the API cache.
/// Without this the next poll re-hit the error stamp, refreshed the
/// OAuth token again, and stormed the token endpoint every poll.
fn cache_api_data(name: &str, data: &Value) {
    let _ = std::fs::create_dir_all(cache_dir());
    let payload = json!({"fetched_at": now_epoch(), "data": data});
    let _ = std::fs::write(
        cache_dir().join(format!("{name}-api.json")), payload.to_string());
}

/// At most one OAuth token-refresh attempt per provider per 5 min
/// (manual --refresh bypasses), so a revoked token cannot turn the
/// 15-30s panel poll into a token-endpoint hammer.
fn token_refresh_gate(name: &str, force: bool) -> bool {
    let path = cache_dir().join(format!("{name}-refresh.json"));
    if !force {
        if let Ok(text) = std::fs::read_to_string(&path) {
            if let Ok(v) = serde_json::from_str::<Value>(&text) {
                let at = v.get("at").and_then(|x| x.as_i64()).unwrap_or(0);
                if now_epoch() - at < 300 {
                    return false;
                }
            }
        }
    }
    let _ = std::fs::create_dir_all(cache_dir());
    let _ = std::fs::write(&path, json!({"at": now_epoch()}).to_string());
    true
}

fn auth_rejected(error: &str) -> bool {
    error.contains("401") || error.contains("403")
}

fn start_of_window_epoch() -> i64 {
    // local midnight 30 days ago
    let today = local_days(now_epoch());
    (today - 30) * 86_400 - local_offset()
}

fn collect_openai_api(config: &Map<String, Value>, refresh: bool) -> Provider {
    let mut provider = Provider::new(
        "openai-api",
        "GPT / OpenAI API",
        "OpenAI Organization Usage API",
    );
    let key = cfg_value(config, "openai_admin_key", &["OPENAI_ADMIN_KEY"]);
    if key.is_empty() {
        provider.status = "not_configured".into();
        provider.note = "未設定 OpenAI Admin key（sk-admin-…）；一般 API key 無法查詢用量".into();
        return provider;
    }
    let start = start_of_window_epoch();
    let headers = vec![format!("Authorization: Bearer {key}")];
    let data = api_cache("openai", refresh, || {
        let usage_url = format!(
            "https://api.openai.com/v1/organization/usage/completions\
             ?start_time={start}&bucket_width=1d&limit=31&group_by=model"
        );
        let costs_url = format!(
            "https://api.openai.com/v1/organization/costs\
             ?start_time={start}&bucket_width=1d&limit=31"
        );
        let usage = curl_json(&usage_url, &headers)?;
        let costs = curl_json(&costs_url, &headers)?;
        Ok(json!({"usage": usage, "costs": costs}))
    });
    let data = match data {
        Ok(d) => d,
        Err(e) => {
            provider.status = "error".into();
            provider.note = format!("OpenAI Usage API 查詢失敗（{e}）");
            return provider;
        }
    };
    if let Some(buckets) = data
        .get("usage")
        .and_then(|u| u.get("data"))
        .and_then(|d| d.as_array())
    {
        for bucket in buckets {
            let when = bucket.get("start_time").and_then(parse_ts);
            if let Some(results) = bucket.get("results").and_then(|r| r.as_array()) {
                for result in results {
                    let input = num(result.get("input_tokens"));
                    let output = num(result.get("output_tokens"));
                    let usage = Usage {
                        input,
                        cached: num(result.get("input_cached_tokens")),
                        output,
                        reasoning: 0,
                        total: input + output,
                        requests: num(result.get("num_model_requests")),
                        cost_usd: 0.0,
                    };
                    provider.add(when, &usage, &str_field(result, "model"), "", "", "");
                }
            }
        }
    }
    if let Some(buckets) = data
        .get("costs")
        .and_then(|u| u.get("data"))
        .and_then(|d| d.as_array())
    {
        for bucket in buckets {
            let when = bucket.get("start_time").and_then(parse_ts);
            if let Some(results) = bucket.get("results").and_then(|r| r.as_array()) {
                for result in results {
                    let amount = result
                        .get("amount")
                        .and_then(|a| a.get("value"))
                        .and_then(|v| v.as_f64())
                        .unwrap_or(0.0);
                    if amount != 0.0 {
                        let usage = Usage { cost_usd: amount, ..Default::default() };
                        provider.add(when, &usage, "", "", "", "");
                    }
                }
            }
        }
    }
    if provider.status != "ok" {
        provider.note = "近 30 天 API 無用量".into();
    }
    provider
}

fn collect_anthropic_api(config: &Map<String, Value>, refresh: bool) -> Provider {
    let mut provider = Provider::new(
        "anthropic-api",
        "Claude API",
        "Anthropic Usage Report API",
    );
    let key = cfg_value(config, "anthropic_admin_key", &["ANTHROPIC_ADMIN_KEY"]);
    if key.is_empty() {
        provider.status = "not_configured".into();
        provider.note = "未設定 Anthropic Admin key".into();
        return provider;
    }
    let start = start_of_window_epoch();
    let (y, m, d) = civil_from_days(start.div_euclid(86_400));
    let starting_at = format!("{y:04}-{m:02}-{d:02}T00:00:00Z");
    let headers = vec![
        format!("x-api-key: {key}"),
        "anthropic-version: 2023-06-01".to_string(),
    ];
    let data = api_cache("anthropic", refresh, || {
        let url = format!(
            "https://api.anthropic.com/v1/organizations/usage_report/messages\
             ?starting_at={starting_at}&bucket_width=1d&group_by%5B%5D=model"
        );
        curl_json(&url, &headers)
    });
    let data = match data {
        Ok(d) => d,
        Err(e) => {
            provider.status = "error".into();
            provider.note = format!("Anthropic Usage API 查詢失敗（{e}）");
            return provider;
        }
    };
    if let Some(buckets) = data.get("data").and_then(|d| d.as_array()) {
        for bucket in buckets {
            let when = bucket.get("starting_at").and_then(parse_ts);
            if let Some(results) = bucket.get("results").and_then(|r| r.as_array()) {
                for result in results {
                    let write: u64 = result
                        .get("cache_creation")
                        .and_then(|c| c.as_object())
                        .map(|obj| obj.values().map(|v| num(Some(v))).sum())
                        .unwrap_or(0);
                    let input = num(result.get("uncached_input_tokens"))
                        + num(result.get("cache_read_input_tokens"))
                        + write;
                    let output = num(result.get("output_tokens"));
                    let usage = Usage {
                        input,
                        cached: num(result.get("cache_read_input_tokens")),
                        output,
                        reasoning: 0,
                        total: input + output,
                        requests: 1,
                        cost_usd: 0.0,
                    };
                    provider.add(when, &usage, &str_field(result, "model"), "", "", "");
                }
            }
        }
    }
    if provider.status != "ok" {
        provider.note = "近 30 天 API 無用量".into();
    }
    provider
}

// ------------------------------------------------------------ collect -----
fn global_ranking(providers: &[Provider], kind: usize, grand_30d: u64) -> Vec<Value> {
    let mut merged: BTreeMap<String, Entry> = BTreeMap::new();
    for provider in providers {
        for entry in provider.breakdowns[kind].values() {
            let key = if kind == 1 {
                if entry.detail.is_empty() {
                    entry.label.clone()
                } else {
                    entry.detail.clone()
                }
            } else {
                format!("{}:{}", provider.id, entry.key)
            };
            let item = merged.entry(key.clone()).or_insert_with(|| Entry {
                key: key.clone(),
                label: entry.label.clone(),
                detail: entry.detail.clone(),
                provider: provider.name.clone(),
                provider_id: provider.id.clone(),
                periods: Default::default(),
                last_event: entry.last_event,
            });
            if kind == 1 && !item.provider.contains(&provider.name) {
                item.provider = format!("{} + {}", item.provider, provider.name);
            }
            for i in 0..3 {
                item.periods[i].add_bucket(&entry.periods[i]);
            }
            if entry.last_event > item.last_event {
                item.last_event = entry.last_event;
            }
        }
    }
    let mut entries: Vec<Entry> = merged.into_values().collect();
    entries.sort_by(|a, b| b.periods[2].total.cmp(&a.periods[2].total));
    entries
        .into_iter()
        .take(10)
        .map(|e| e.to_json(grand_30d))
        .collect()
}

fn collect(refresh: bool, use_api: bool, use_cache: bool, include_local: bool) -> Value {
    let config = load_config();
    let mut cache = FileCache::new(use_cache);
    let mut keep: HashSet<String> = HashSet::new();
    let mut providers = vec![
        collect_codex(&mut cache, &mut keep),
        collect_gemini(&mut cache, &mut keep, &config),
        collect_claude(&mut cache, &mut keep),
        collect_opencode(&mut cache, &mut keep),
    ];
    cache.save(&keep);
    // Network phase in parallel: opening the panel used to wait for up
    // to nine sequential HTTPS calls (GPT/Claude/Gemini quota, OpenAI,
    // Anthropic, OpenRouter, DeepSeek) plus nvidia-smi/Ollama probes.
    // Each writes only its own cache/credential file, so threads are
    // independent; wall time is now the slowest single call.
    let (local, extra) = std::thread::scope(|scope| {
        let local_handle = if include_local {
            Some(scope.spawn(move || local_status(refresh)))
        } else {
            None
        };
        if use_api {
            let cfg = &config;
            let openai = scope.spawn(move || collect_openai_api(cfg, refresh));
            let anthropic =
                scope.spawn(move || collect_anthropic_api(cfg, refresh));
            let openrouter = scope.spawn(move || {
                key_provider_quota(
                    cfg, refresh, "openrouter", "OpenRouter",
                    "openrouter_api_key", "OPENROUTER_API_KEY",
                    "https://openrouter.ai/api/v1/auth/key",
                )
            });
            let deepseek = scope.spawn(move || {
                key_provider_quota(
                    cfg, refresh, "deepseek", "DeepSeek",
                    "deepseek_api_key", "DEEPSEEK_API_KEY",
                    "https://api.deepseek.com/user/balance",
                )
            });
            let mut quota_handles = Vec::new();
            for provider in providers.iter_mut() {
                match provider.id.as_str() {
                    "codex" => quota_handles.push(scope.spawn(move || {
                        apply_gpt_quota(provider, refresh);
                    })),
                    "claude-code" => quota_handles.push(scope.spawn(move || {
                        apply_claude_quota(provider, refresh);
                    })),
                    "gemini" => quota_handles.push(scope.spawn(move || {
                        apply_gemini_quota(provider, refresh);
                    })),
                    _ => {}
                }
            }
            for handle in quota_handles {
                let _ = handle.join();
            }
            let extra = [
                openai.join().ok(),
                anthropic.join().ok(),
                openrouter.join().ok().flatten(),
                deepseek.join().ok().flatten(),
            ];
            (local_handle.and_then(|h| h.join().ok()), extra)
        } else {
            (local_handle.and_then(|h| h.join().ok()), [None, None, None, None])
        }
    });
    for provider in extra.into_iter().flatten() {
        providers.push(provider);
    }
    if use_api {
        for provider in &providers {
            notify_quota_refill(provider);
        }
    }
    let mut totals: [Bucket; 3] = Default::default();
    for provider in &providers {
        for i in 0..3 {
            totals[i].add_bucket(&provider.buckets[i]);
        }
    }
    let grand = totals[2].total;
    json!({
        "version": VERSION,
        "generated_at": format_local(now_epoch()),
        "providers": providers.iter().map(|p| p.to_json()).collect::<Vec<_>>(),
        "totals": periods_json(&totals),
        "top_models": global_ranking(&providers, 0, grand),
        "top_places": global_ranking(&providers, 1, grand),
        "top_sessions": global_ranking(&providers, 2, grand),
        "local": local.unwrap_or(Value::Null),
        "needs_setup": !std::path::Path::new(&format!(
            "{}/.config/tokensteve/config.json",
            std::env::var("HOME").unwrap_or_default())).exists(),
    })
}

// ---------------------------------------------------------------- text ----
fn fmt_tokens(value: u64) -> String {
    if value >= 1_000_000 {
        format!("{:.2}M", value as f64 / 1_000_000.0)
    } else if value >= 1_000 {
        format!("{:.1}k", value as f64 / 1_000.0)
    } else {
        value.to_string()
    }
}

fn bucket_total(report: &Value, period: &str) -> u64 {
    report
        .get("totals")
        .and_then(|t| t.get(period))
        .and_then(|b| b.get("total"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0)
}


fn meme_line(report: &Value) -> String {
    let mut max_used = 0.0f64;
    if let Some(providers) = report.get("providers").and_then(|v| v.as_array()) {
        for provider in providers {
            if let Some(limits) = provider.get("rate_limits").and_then(|v| v.as_array()) {
                for limit in limits {
                    let used = limit
                        .get("used_percent")
                        .and_then(|v| v.as_f64())
                        .unwrap_or(0.0);
                    if used > max_used {
                        max_used = used;
                    }
                }
            }
        }
    }
    let today = report
        .get("totals")
        .and_then(|t| t.get("today"))
        .and_then(|b| b.get("total"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0);
    // No quota data: grade by today's burn instead.
    let score = if max_used > 0.0 {
        max_used
    } else if today >= 100_000_000 {
        95.0
    } else if today >= 50_000_000 {
        70.0
    } else if today >= 10_000_000 {
        50.0
    } else if today >= 1_000_000 {
        30.0
    } else if today > 0 {
        10.0
    } else {
        0.0
    };
    let line = if score >= 100.0 {
        "SWARM IT!!! 額度用滿了，等重置"
    } else if score >= 90.0 {
        "算力不足… hushus，would you like fries with that?"
    } else if score >= 70.0 {
        "MORE AGENTS, MORE CODE, MORE TOKENS! 麥當勞打工預備"
    } else if score >= 50.0 {
        "API CALL!!! tokenmaxxing 中，MEGACOOK"
    } else if score >= 30.0 {
        "treasure or trash? 燒了再說"
    } else if score >= 10.0 {
        "算力不足？這叫 tokenminning，省著點"
    } else {
        "usage 0：你還在用自己的腦想嗎？hushus"
    };
    format!("Steve 評語：{line}")
}

fn print_text(report: &Value) {
    println!(
        "TokenSteve  {}",
        report.get("generated_at").and_then(|v| v.as_str()).unwrap_or("")
    );
    println!("{}", meme_line(report));
    println!("{:<18}{:>10}{:>10}{:>10}  備註", "來源", "今天", "7 天", "30 天");
    if let Some(providers) = report.get("providers").and_then(|v| v.as_array()) {
        for provider in providers {
            let total = |period: &str| {
                provider
                    .get("periods")
                    .and_then(|p| p.get(period))
                    .and_then(|b| b.get("total"))
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0)
            };
            let mut extra = str_field(provider, "note");
            if let Some(limits) = provider.get("rate_limits").and_then(|v| v.as_array()) {
                if !limits.is_empty() {
                    let text: Vec<String> = limits
                        .iter()
                        .map(|l| {
                            format!(
                                "{} {:.0}%",
                                str_field(l, "label"),
                                l.get("used_percent").and_then(|v| v.as_f64()).unwrap_or(0.0)
                            )
                        })
                        .collect();
                    extra = format!("{}  {}", text.join(" · "), extra).trim().to_string();
                }
            }
            println!(
                "{:<18}{:>10}{:>10}{:>10}  {}",
                str_field(provider, "name"),
                fmt_tokens(total("today")),
                fmt_tokens(total("7d")),
                fmt_tokens(total("30d")),
                extra
            );
        }
    }
    println!(
        "{:<18}{:>10}{:>10}{:>10}",
        "合計",
        fmt_tokens(bucket_total(report, "today")),
        fmt_tokens(bucket_total(report, "7d")),
        fmt_tokens(bucket_total(report, "30d"))
    );
    for (title, key) in [
        ("燒最兇的模型（30 天）", "top_models"),
        ("燒最兇的地方／專案（30 天）", "top_places"),
        ("燒最兇的 session（30 天）", "top_sessions"),
    ] {
        if let Some(entries) = report.get(key).and_then(|v| v.as_array()) {
            if entries.is_empty() {
                continue;
            }
            println!("\n{title}");
            for entry in entries.iter().take(5) {
                let total = |period: &str| {
                    entry
                        .get("periods")
                        .and_then(|p| p.get(period))
                        .and_then(|b| b.get("total"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(0)
                };
                let detail = str_field(entry, "detail");
                let label = str_field(entry, "label");
                println!(
                    "  {:<36} [{}] 今天 {} · 30 天 {} ({:.1}%){}",
                    label,
                    str_field(entry, "provider"),
                    fmt_tokens(total("today")),
                    fmt_tokens(total("30d")),
                    entry
                        .get("share_30d_percent")
                        .and_then(|v| v.as_f64())
                        .unwrap_or(0.0),
                    if !detail.is_empty() && detail != label {
                        format!("  {detail}")
                    } else {
                        String::new()
                    }
                );
            }
        }
    }
}

fn init_config() -> i32 {
    let path = config_dir().join("tokensteve").join("config.json");
    if path.exists() {
        println!("設定檔已存在，不覆寫：{}", path.display());
        return 0;
    }
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let template = json!({
        "_說明": "填入需要的 key 即可；留空的來源只統計本機 CLI 紀錄。此檔權限 0600，請勿分享。",
        "openai_admin_key": "",
        "anthropic_admin_key": "",
        "gemini_api_key": "",
        "github_token": "",
        "_github_token說明": "私有更新通道的唯讀 token（fine-grained PAT，只給 tokensteve repo 的 Contents read）",
    });
    let text = serde_json::to_string_pretty(&template).unwrap_or_default();
    if std::fs::write(&path, text + "\n").is_err() {
        eprintln!("無法建立設定檔：{}", path.display());
        return 1;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    }
    println!("已建立：{}", path.display());
    0
}

// ------------------------------------------------------- music search ---
fn url_encode(s:&str)->String{let mut o=String::new();for b in s.bytes(){match b{b'A'..=b'Z'|b'a'..=b'z'|b'0'..=b'9'|b'-'|b'_'|b'.'|b'~'=>o.push(b as char),_=>o.push_str(&format!("%{b:02X}"))}}o}
fn spotify_creds()->(String,String){
 let cfg=load_config();
 let mut id=cfg_value(&cfg,"spotify_client_id",&["SPOTIPY_CLIENT_ID","SPOTIFY_CLIENT_ID"]);
 let mut sec=cfg_value(&cfg,"spotify_client_secret",&["SPOTIPY_CLIENT_SECRET","SPOTIFY_CLIENT_SECRET"]);
 if id.is_empty()||sec.is_empty(){
  if let Ok(t)=std::fs::read_to_string(home_dir().join(".spotify_env")){
   for line in t.lines(){let l=line.trim().trim_start_matches("export ").trim();
    if let Some((k,v))=l.split_once('='){let v=v.trim().trim_matches('"').trim_matches('\'');
     match k.trim(){"SPOTIPY_CLIENT_ID"|"SPOTIFY_CLIENT_ID"=>id=v.into(),"SPOTIPY_CLIENT_SECRET"|"SPOTIFY_CLIENT_SECRET"=>sec=v.into(),_=>{}}}}}
 }
 (id,sec)
}
fn spotify_search(q:&str)->Result<Vec<Value>,String>{
 let (id,sec)=spotify_creds();
 if id.is_empty()||sec.is_empty(){return Err("未設定 Spotify API（~/.spotify_env）".into())}
 // token via curl stdin config (secret never in argv)
 let mut cfg=format!("url = \"https://accounts.spotify.com/api/token\"\nsilent\nmax-time = 6\ndata = \"grant_type=client_credentials\"\nuser = \"{}:{}\"\n",id.replace('"',""),sec.replace('"',""));
 cfg.push_str("write-out = \"\\n%{http_code}\"\n");
 let mut child=Command::new("curl").args(["-K","-"]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|_|"curl unavailable".to_string())?;
 if let Some(mut i)=child.stdin.take(){let _=i.write_all(cfg.as_bytes());}
 let mut out=String::new(); if let Some(mut o)=child.stdout.take(){let _=o.read_to_string(&mut out);} let _=child.wait();
 let body=out.rsplit('\n').nth(1).unwrap_or(&out);
 let tok:Value=serde_json::from_str(body).map_err(|_|"Spotify 授權失敗".to_string())?;
 let token=str_field(&tok,"access_token"); if token.is_empty(){return Err(format!("Spotify 授權失敗（{}）",tok.get("error_description").and_then(|x|x.as_str()).unwrap_or("檢查 ~/.spotify_env 的 SPOTIPY_CLIENT_ID/SECRET")))}
 let url=format!("https://api.spotify.com/v1/search?q={}&type=track&limit=8",url_encode(q));
 let data=curl_json(&url,&[format!("Authorization: Bearer {token}")])?;
 let mut v=Vec::new();
 if let Some(items)=data.pointer("/tracks/items").and_then(|x|x.as_array()){
  for t in items.iter().take(8){
   v.push(json!({"source":"spotify","title":str_field(t,"name"),
    "artist":t.pointer("/artists/0/name").and_then(|x|x.as_str()).unwrap_or(""),
    "duration_ms":t.get("duration_ms").and_then(|x|x.as_u64()).unwrap_or(0),
    "uri":str_field(t,"uri")}));
  }}
 Ok(v)
}
fn local_search(q:&str)->Vec<Value>{
 let ql=q.to_lowercase(); let mut v=Vec::new();
 let roots=[home_dir().join("Music"),home_dir().join("音樂")];
 let mut stack:Vec<(PathBuf,u8)>=roots.into_iter().filter(|p|p.is_dir()).map(|p|(p,0)).collect();
 let mut seen=0usize;
 while let Some((dir,depth))=stack.pop(){
  if v.len()>=8||seen>20000{break}
  if let Ok(rd)=std::fs::read_dir(&dir){
   for e in rd.flatten(){seen+=1;let path=e.path();
    if path.is_dir(){if depth<4{stack.push((path,depth+1));}continue}
    let ext=path.extension().and_then(|x|x.to_str()).unwrap_or("").to_lowercase();
    if !matches!(ext.as_str(),"flac"|"mp3"|"wav"|"m4a"|"ogg"|"opus"){continue}
    let name=path.file_stem().and_then(|x|x.to_str()).unwrap_or("").to_string();
    if name.to_lowercase().contains(&ql){
     v.push(json!({"source":"local","title":name,"artist":"","duration_ms":0,"uri":path.to_string_lossy()}));
     if v.len()>=8{break}
    }}}}
 v
}
fn music_search(q:&str,source:&str)->Value{
 let (spotify,error)=if source=="local"{(Vec::new(),String::new())}else{match spotify_search(q){Ok(v)=>(v,String::new()),Err(e)=>(Vec::new(),e)}};
 let local=if source=="spotify"{Vec::new()}else{local_search(q)};
 json!({"query":q,"source":source,"spotify":spotify,"local":local,"error":error})
}
// Spotify's MPRIS OpenUri raises its window (steals focus). User wants
// background playback: a detached helper polls briefly and, only if the
// Spotify window became the active window, minimizes it via KWin scripting.
// If Spotify was already focused by the user before the click it would also
// be minimized -- acceptable: search-click means "play in background".
fn minimize_spotify_if_active(){
 for _ in 0..12{
  std::thread::sleep(std::time::Duration::from_millis(350));
  let js="const ws=workspace.windowList?workspace.windowList():workspace.clientList();for(const w of ws){const c=(w.resourceClass||'').toLowerCase();const n=(w.resourceName||'').toLowerCase();if((c.includes('spotify')||n.includes('spotify'))&&w.active&&!w.minimized){w.minimized=true;}}";
  let path=std::env::temp_dir().join(format!("tokensteve-min-{}.js",std::process::id()));
  if std::fs::write(&path,js).is_err(){return}
  let out=Command::new("busctl").args(["--user","call","org.kde.KWin","/Scripting","org.kde.kwin.Scripting","loadScript","ss",path.to_str().unwrap_or(""),"tokensteve-min"]).output();
  let _=std::fs::remove_file(&path);
  if let Ok(o)=out{
   let s=String::from_utf8_lossy(&o.stdout);
   if let Some(id)=s.split_whitespace().last(){
    let obj=format!("/Scripting/Script{id}");
    let _=Command::new("busctl").args(["--user","call","org.kde.KWin",&obj,"org.kde.kwin.Script","run"]).stdout(Stdio::null()).stderr(Stdio::null()).status();
    let _=Command::new("busctl").args(["--user","call","org.kde.KWin","/Scripting","org.kde.kwin.Scripting","unloadScript","s","tokensteve-min"]).stdout(Stdio::null()).stderr(Stdio::null()).status();
   }
  }
 }
}
fn spawn_minimizer(){
 if let Ok(exe)=std::env::current_exe(){
  let _=Command::new(exe).arg("--minimize-spotify-bg").stdout(Stdio::null()).stderr(Stdio::null()).stdin(Stdio::null()).spawn();
 }
}
fn music_play(uri:&str)->i32{
 if uri.starts_with("spotify:track:")&&uri.len()<64&&uri.chars().all(|c|c.is_ascii_alphanumeric()||c==':'){
  spawn_minimizer();
  let ok=Command::new("busctl").args(["--user","call","org.mpris.MediaPlayer2.spotify","/org/mpris/MediaPlayer2","org.mpris.MediaPlayer2.Player","OpenUri","s",uri]).stdout(Stdio::null()).stderr(Stdio::null()).status().map(|s|s.success()).unwrap_or(false);
  if !ok{let _=Command::new("spotify").args(["--uri",uri]).stdout(Stdio::null()).stderr(Stdio::null()).spawn();}
  return 0;
 }
 let path=Path::new(uri);
 let ext=path.extension().and_then(|x|x.to_str()).unwrap_or("").to_lowercase();
 if path.is_file()&&matches!(ext.as_str(),"flac"|"mp3"|"wav"|"m4a"|"ogg"|"opus"){
  let _=Command::new("xdg-open").arg(path).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
  return 0;
 }
 eprintln!("不支援的播放目標");1
}

// ------------------------------------------------------------- volume ---
fn run_out(cmd:&str,args:&[&str])->Option<String>{
 let o=Command::new(cmd).args(args).stderr(Stdio::null()).output().ok()?;
 if o.status.success(){Some(String::from_utf8_lossy(&o.stdout).into_owned())}else{None}
}
fn volume_state()->Value{
 if let Some(out)=run_out("wpctl",&["get-volume","@DEFAULT_AUDIO_SINK@"]){
  // "Volume: 0.50" or "Volume: 0.50 [MUTED]"
  let muted=out.contains("MUTED");
  if let Some(v)=out.split_whitespace().nth(1).and_then(|x|x.parse::<f64>().ok()){
   return json!({"percent":(v*100.0).round() as i64,"muted":muted,"backend":"wpctl"});
  }
 }
 if let Some(out)=run_out("pactl",&["get-sink-volume","@DEFAULT_SINK@"]){
  if let Some(pct)=out.split('/').nth(1).and_then(|x|x.trim().trim_end_matches('%').trim().parse::<i64>().ok()){
   let muted=run_out("pactl",&["get-sink-mute","@DEFAULT_SINK@"]).map(|m|m.contains("yes")).unwrap_or(false);
   return json!({"percent":pct,"muted":muted,"backend":"pactl"});
  }
 }
 json!({"percent":-1,"muted":false,"backend":"","error":"wpctl/pactl unavailable"})
}
fn volume_set(pct:i64)->Value{
 // No read-back: the slider is optimistic and polls separately.
 // Reading back doubled the wpctl/pactl spawns on every drag tick.
 let pct=pct.clamp(0,100);
 let frac=format!("{:.2}",pct as f64/100.0);
 if run_out("wpctl",&["set-volume","@DEFAULT_AUDIO_SINK@", &frac]).is_some(){
  return json!({"percent":pct,"backend":"wpctl"});
 }
 let p=format!("{pct}%");
 if run_out("pactl",&["set-sink-volume","@DEFAULT_SINK@", &p]).is_some(){
  return json!({"percent":pct,"backend":"pactl"});
 }
 json!({"percent":-1,"backend":"","error":"wpctl/pactl unavailable"})
}
fn volume_mute_toggle()->Value{
 if run_out("wpctl",&["set-mute","@DEFAULT_AUDIO_SINK@","toggle"]).is_some(){return volume_state();}
 let _=run_out("pactl",&["set-sink-mute","@DEFAULT_SINK@","toggle"]);
 volume_state()
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let has = |flag: &str| args.iter().any(|a| a == flag);
    if has("--help") || has("-h") {
        println!(
            "TokenSteve {VERSION} — 追蹤 Codex / Gemini / Claude / OpenCode / GPT API 的 token 用量\n\n\
             用法：tokensteve [--json] [--refresh] [--no-api] [--no-cache] [--no-local] [--init-config] [--version]\n       \
             tokensteve --check-update [--json]   檢查新版\n       \
             tokensteve --self-update             下載並安裝新版（pkexec）"
        );
        return;
    }
    if has("--version") {
        println!("{VERSION}");
        return;
    }
    if has("--setup") {
        std::process::exit(setup());
    }
    if has("--init-config") {
        std::process::exit(init_config());
    }
    if has("--check-update") {
        let info = check_update(&load_config());
        if has("--json") {
            println!("{}", info);
        } else if info.get("update_available").and_then(|v| v.as_bool()) == Some(true) {
            println!(
                "有新版 {}（目前 {}）：{}",
                str_field(&info, "latest"),
                VERSION,
                str_field(&info, "notes")
            );
        } else if let Some(error) = info.get("error").and_then(|v| v.as_str()) {
            println!("檢查更新失敗（{error}），目前 {VERSION}");
        } else {
            println!("已是最新版 {VERSION}");
        }
        return;
    }
    if has("--self-update") {
        std::process::exit(self_update(&load_config()));
    }
    if has("--music-search") {
        let q = args.iter().skip_while(|a| *a != "--music-search").nth(1).cloned().unwrap_or_default();
        let src=args.iter().skip_while(|a| *a != "--source").nth(1).cloned().unwrap_or_else(||"spotify".into());
        println!("{}", music_search(&q,&src));
        return;
    }
    if has("--minimize-spotify-bg") {
        minimize_spotify_if_active();
        return;
    }
    if has("--volume") {
        println!("{}", volume_state());
        return;
    }
    if has("--volume-set") {
        let n: i64 = args.iter().skip_while(|a| *a != "--volume-set").nth(1).and_then(|x| x.parse().ok()).unwrap_or(-1);
        if n < 0 { eprintln!("usage: --volume-set 0..100"); std::process::exit(2); }
        println!("{}", volume_set(n));
        return;
    }
    if has("--volume-mute") {
        println!("{}", volume_mute_toggle());
        return;
    }
    if has("--music-play") {
        let uri = args.iter().skip_while(|a| *a != "--music-play").nth(1).cloned().unwrap_or_default();
        std::process::exit(music_play(&uri));
    }
    if has("--ping") {
        std::process::exit(ping_providers());
    }
    let report = collect(
        has("--refresh"),
        !has("--no-api"),
        !has("--no-cache"),
        !has("--no-local"),
    );
    if has("--json") {
        println!("{}", report);
    } else {
        print_text(&report);
    }
}


// ---------------------------------------------------------- self-update ---
const DEFAULT_UPDATE_URL: &str =
    "https://api.github.com/repos/NoahKuowithme/tokensteve/contents/update.json";

fn update_headers(config: &Map<String, Value>) -> Vec<String> {
    let token = cfg_value(config, "github_token", &["TOKENSTEVE_GITHUB_TOKEN"]);
    let mut headers = vec!["Accept: application/vnd.github.raw+json".to_string()];
    if !token.is_empty() {
        headers.push(format!("Authorization: Bearer {token}"));
    }
    headers
}

fn version_tuple(v: &str) -> (u64, u64, u64) {
    let mut parts = v.trim().trim_start_matches('v').split('.');
    let mut next = || {
        parts
            .next()
            .and_then(|p| p.parse::<u64>().ok())
            .unwrap_or(0)
    };
    (next(), next(), next())
}

fn fetch_manifest(config: &Map<String, Value>) -> Result<Value, String> {
    let url = {
        let configured = cfg_value(config, "update_url", &["TOKENSTEVE_UPDATE_URL"]);
        if configured.is_empty() {
            DEFAULT_UPDATE_URL.to_string()
        } else {
            configured
        }
    };
    curl_json(&url, &update_headers(config))
}

fn check_update(config: &Map<String, Value>) -> Value {
    match fetch_manifest(config) {
        Ok(manifest) => {
            let latest = str_field(&manifest, "version");
            json!({
                "current": VERSION,
                "latest": latest,
                "update_available": version_tuple(&latest) > version_tuple(VERSION),
                "deb_url": str_field(&manifest, "deb_url"),
                "sha256": str_field(&manifest, "sha256"),
                "notes": str_field(&manifest, "notes"),
            })
        }
        Err(e) => json!({
            "current": VERSION,
            "latest": "",
            "update_available": false,
            "error": e,
        }),
    }
}

fn self_update(config: &Map<String, Value>) -> i32 {
    let info = check_update(config);
    if info.get("error").is_some() {
        eprintln!(
            "檢查更新失敗：{}",
            info.get("error").and_then(|v| v.as_str()).unwrap_or("")
        );
        return 1;
    }
    if info.get("update_available").and_then(|v| v.as_bool()) != Some(true) {
        println!("已是最新版 {VERSION}");
        return 0;
    }
    let latest = str_field(&info, "latest");
    let deb_url = str_field(&info, "deb_url");
    let expected_sha = str_field(&info, "sha256").to_lowercase();
    if deb_url.is_empty() {
        eprintln!("更新資訊缺少 deb_url");
        return 1;
    }
    let dest = std::env::temp_dir().join(format!("tokensteve_{latest}_amd64.deb"));
    println!("下載 TokenSteve {latest} …");
    let raw_dest = if deb_url.ends_with(".b64") {
        dest.with_extension("deb.b64")
    } else {
        dest.clone()
    };
    let mut config_text = format!(
        "url = \"{}\"\noutput = \"{}\"\nfail\nsilent\nshow-error\nlocation\nmax-time = 120\n",
        deb_url.replace('"', ""),
        raw_dest.display()
    );
    for header in update_headers(config) {
        config_text.push_str(&format!(
            "header = \"{}\"\n",
            header.replace('\\', "\\\\").replace('"', "\\\"")
        ));
    }
    let downloaded = Command::new("curl")
        .args(["-K", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .spawn()
        .and_then(|mut child| {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(config_text.as_bytes());
            }
            child.wait()
        })
        .map(|s| s.success())
        .unwrap_or(false);
    if !downloaded {
        eprintln!("下載失敗：{deb_url}");
        return 1;
    }
    if raw_dest != dest {
        let decoded = std::fs::File::create(&dest)
            .ok()
            .and_then(|out| {
                Command::new("base64")
                    .args(["-d"])
                    .arg(&raw_dest)
                    .stdout(out)
                    .status()
                    .ok()
            })
            .map(|s| s.success())
            .unwrap_or(false);
        if !decoded {
            eprintln!("base64 解碼失敗");
            return 1;
        }
    }
    if !expected_sha.is_empty() {
        let actual = Command::new("sha256sum")
            .arg(&dest)
            .output()
            .ok()
            .and_then(|o| String::from_utf8(o.stdout).ok())
            .and_then(|s| s.split_whitespace().next().map(|x| x.to_lowercase()))
            .unwrap_or_default();
        if actual != expected_sha {
            eprintln!("SHA-256 不符，取消安裝（預期 {expected_sha}，實際 {actual}）");
            return 1;
        }
        println!("SHA-256 驗證通過");
    }
    if std::env::var("TOKENSTEVE_UPDATE_DRY_RUN").is_ok() {
        println!("dry-run：已下載並驗證 {}，未安裝", dest.display());
        return 0;
    }
    println!("安裝中（會跳出密碼視窗）…");
    let installed = Command::new("pkexec")
        .args(["apt-get", "install", "-y"])
        .arg(&dest)
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    if installed {
        println!("已更新到 {latest}，重新加入 widget 或重啟 plasmashell 後生效");
        0
    } else {
        eprintln!("安裝失敗或已取消；deb 留在 {}", dest.display());
        1
    }
}


// ------------------------------------------------------------- setup ------
fn prompt_secret(label: &str, current_set: bool) -> String {
    use std::io::BufRead;
    print!(
        "{label}{}（貼上後 Enter，輸入不顯示；直接 Enter 跳過）：",
        if current_set { "（已設定）" } else { "" }
    );
    let _ = std::io::stdout().flush();
    let _ = Command::new("stty").arg("-echo").stderr(Stdio::null()).status();
    let mut line = String::new();
    let _ = std::io::stdin().lock().read_line(&mut line);
    let _ = Command::new("stty").arg("echo").stderr(Stdio::null()).status();
    println!();
    line.trim().to_string()
}

fn setup() -> i32 {
    let path = config_dir().join("tokensteve").join("config.json");
    let mut config = load_config();
    println!("TokenSteve API 串接設定（key 只存在本機 {}，權限 0600）", path.display());
    println!("1. OpenAI Admin key：platform.openai.com → Settings → Organization → Admin keys");
    println!("2. Anthropic Admin key：console.anthropic.com → Settings → Admin keys");
    println!("3. GitHub 唯讀 token：github.com → Settings → Developer settings → Fine-grained tokens");
    println!("   （Repository access 只選 tokensteve，Contents Read-only）\n");
    for (key, label) in [
        ("openai_admin_key", "OpenAI Admin key (sk-admin-…)"),
        ("anthropic_admin_key", "Anthropic Admin key"),
        ("github_token", "GitHub 唯讀 token (github_pat_…)"),
        ("openrouter_api_key", "OpenRouter API key（可跳過）"),
        ("deepseek_api_key", "DeepSeek API key（可跳過）"),
    ] {
        let current = config
            .get(key)
            .and_then(|v| v.as_str())
            .map(|s| !s.is_empty())
            .unwrap_or(false);
        let value = prompt_secret(label, current);
        if !value.is_empty() {
            config.insert(key.to_string(), Value::String(value));
        }
    }
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let text = serde_json::to_string_pretty(&Value::Object(config.clone()))
        .unwrap_or_default();
    if std::fs::write(&path, text + "\n").is_err() {
        eprintln!("無法寫入設定檔：{}", path.display());
        return 1;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    }
    println!("\n已儲存。驗證中…");
    let info = check_update(&config);
    if info.get("update_available").and_then(|v| v.as_bool()) == Some(true) {
        println!("更新通道：通（有新版 {}，widget 點「立即更新」或跑 tokensteve --self-update）",
                 str_field(&info, "latest"));
    } else if let Some(error) = info.get("error").and_then(|v| v.as_str()) {
        println!("更新通道：未通（{error}）——檢查 github_token 是否填對、權限是否選到 tokensteve repo");
    } else {
        println!("更新通道：通（已是最新版 {VERSION}）");
    }
    let report = collect(true, true, true, false);
    if let Some(providers) = report.get("providers").and_then(|v| v.as_array()) {
        for provider in providers {
            let id = str_field(provider, "id");
            if id == "openai-api" || id == "anthropic-api" {
                let total = provider
                    .get("periods")
                    .and_then(|p| p.get("30d"))
                    .and_then(|b| b.get("total"))
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0);
                println!(
                    "{}：{}（近 30 天 {} tokens）",
                    str_field(provider, "name"),
                    str_field(provider, "status"),
                    fmt_tokens(total)
                );
                let note = str_field(provider, "note");
                if !note.is_empty() {
                    println!("  {note}");
                }
            }
        }
    }
    0
}


// -------------------------------------------------------- GPT quota -------
// ChatGPT subscription 5h/weekly windows via the Codex OAuth token stored
// locally in ~/.codex/auth.json. The token is read on this machine only,
// sent only to chatgpt.com, and never printed or stored elsewhere.
fn fetch_gpt_quota(refresh: bool) -> Option<Value> {
    let codex_home = match std::env::var("CODEX_HOME") {
        Ok(v) if !v.is_empty() => PathBuf::from(v),
        _ => home_dir().join(".codex"),
    };
    let auth_path = codex_home.join("auth.json");
    let text = std::fs::read_to_string(&auth_path).ok()?;
    let mut auth: Value = serde_json::from_str(&text).ok()?;
    let account_id = auth.get("tokens")
        .and_then(|t| t.get("account_id"))
        .and_then(|v| v.as_str()).unwrap_or("").to_string();
    let query = |access: &str| -> Result<Value, String> {
        let mut headers = vec![
            format!("Authorization: Bearer {access}"),
            "User-Agent: codex_cli_rs".to_string(),
            "Accept: application/json".to_string(),
        ];
        if !account_id.is_empty() {
            headers.push(format!("ChatGPT-Account-Id: {account_id}"));
        }
        curl_json("https://chatgpt.com/backend-api/wham/usage", &headers)
            .and_then(|v| if v.get("rate_limit").is_some() {
                Ok(v)
            } else {
                Err("quota query failed".to_string())
            })
    };
    let access = auth.get("tokens")
        .and_then(|t| t.get("access_token"))
        .and_then(|v| v.as_str()).unwrap_or("").to_string();
    if !access.is_empty() {
        match api_cache_ttl("gpt-quota", refresh, 60, || query(&access)) {
            Ok(v) if v.get("rate_limit").is_some() => return Some(v),
            // Network/5xx: keep the error-stamp backoff, do not burn
            // a token refresh on a transient failure.
            Err(e) if !auth_rejected(&e) => return None,
            _ => {}
        }
    }
    if !token_refresh_gate("gpt-quota", refresh) {
        return None;
    }
    // Access token expired: refresh it like the Codex CLI would.
    let refresh_token = auth.get("tokens")
        .and_then(|t| t.get("refresh_token"))
        .and_then(|v| v.as_str()).unwrap_or("").to_string();
    if refresh_token.is_empty() {
        return None;
    }
    let body = json!({
        "client_id": "app_EMoamEEZ73f0CkXaXp7hrann",
        "grant_type": "refresh_token",
        "refresh_token": refresh_token,
        "scope": "openid profile email",
    }).to_string();
    let resp = match curl_json_post(
        "https://auth.openai.com/oauth/token", &[], &body) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("tokensteve: codex token refresh failed: {e}");
            return None;
        }
    };
    if resp.get("access_token").is_none() {
        eprintln!("tokensteve: codex token refresh rejected: {}",
            resp.get("error").map(|v| v.to_string()).unwrap_or_default());
        return None;
    }
    let new_access = resp.get("access_token")?.as_str()?.to_string();
    if let Some(tokens) = auth.get_mut("tokens").and_then(|t| t.as_object_mut()) {
        tokens.insert("access_token".into(), json!(new_access));
        if let Some(rt) = resp.get("refresh_token").and_then(|v| v.as_str()) {
            tokens.insert("refresh_token".into(), json!(rt));
        }
        if let Some(idt) = resp.get("id_token").and_then(|v| v.as_str()) {
            tokens.insert("id_token".into(), json!(idt));
        }
    }
    if let Ok(serialized) = serde_json::to_string_pretty(&auth) {
        let _ = std::fs::write(&auth_path, serialized);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(
                &auth_path, std::fs::Permissions::from_mode(0o600));
        }
    }
    let usage = query(&new_access).ok()?;
    cache_api_data("gpt-quota", &usage);
    Some(usage)
}

fn apply_gpt_quota(provider: &mut Provider, refresh: bool) {
    // Live quota API wins: session-file rate_limits are snapshots from the
    // last Codex run and stay at 100% after a reset until Codex runs again.
    let Some(usage) = fetch_gpt_quota(refresh) else {
        return;
    };
    let mut fresh = Vec::new();
    if provider.plan.is_empty() {
        provider.plan = str_field(&usage, "plan_type");
    }
    let Some(rate_limit) = usage.get("rate_limit") else {
        return;
    };
    for (key, fallback) in [
        ("primary_window", "5 小時"),
        ("secondary_window", "每週"),
    ] {
        let Some(window) = rate_limit.get(key) else {
            continue;
        };
        if !window.is_object() {
            continue;
        }
        let seconds = num(window.get("limit_window_seconds"));
        let label = if seconds > 0 && seconds <= 6 * 3600 {
            format!("{} 小時", (seconds as f64 / 3600.0).round() as u64)
        } else if seconds > 0 {
            format!("{} 天", (seconds as f64 / 86_400.0).round() as u64)
        } else {
            fallback.to_string()
        };
        let resets_epoch = window.get("reset_at")
            .and_then(parse_ts)
            .filter(|r| *r > 0)
            .or_else(|| window.get("reset_after_seconds")
                .and_then(|v| v.as_i64())
                .map(|secs| now_epoch() + secs));
        fresh.push(json!({
            "label": label,
            "used_percent": window.get("used_percent")
                .and_then(|v| v.as_f64()).unwrap_or(0.0),
            "window_minutes": seconds / 60,
            "resets_at": resets_epoch.map(format_local),
            "source": "live",
        }));
    }
    // Live response wins outright, even if it carries no windows:
    // never let an older session snapshot resurface underneath it.
    provider.rate_limits = fresh;
    if !provider.rate_limits.is_empty() && provider.status != "ok" {
        provider.status = "ok".into();
        provider.note = "ChatGPT 訂閱額度（Codex 登入）".into();
    }
}


// Notify when a quota window refills: previously well used, now near zero.
fn notify_quota_refill(provider: &Provider) {
    if provider.rate_limits.is_empty() {
        return;
    }
    let path = cache_dir().join("quota-state.json");
    let previous: Value = std::fs::read_to_string(&path)
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or(json!({}));
    let mut current = previous.as_object().cloned().unwrap_or_default();
    for limit in &provider.rate_limits {
        let label = str_field(limit, "label");
        let used = limit
            .get("used_percent")
            .and_then(|v| v.as_f64())
            .unwrap_or(0.0);
        let key = format!("{}:{}", provider.id, label);
        current.insert(key.clone(), json!(used));
        let before = previous
            .get(&key)
            .and_then(|v| v.as_f64())
            .unwrap_or(0.0);
        if before >= 50.0 && used <= 5.0 {
            let icon = "/usr/share/plasma/plasmoids/org.tokensteve.widget/contents/images/steve.gif";
            let _ = Command::new("notify-send")
                .args([
                    "-a",
                    "TokenSteve",
                    "-i",
                    icon,
                    "-u",
                    "normal",
                    "SWARM IT",
                    &format!("{} {label}額度已重置，SWARM IT！", provider.name),
                ])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn();
        }
    }
    if Value::Object(current.clone()) != previous {
        let _ = std::fs::create_dir_all(cache_dir());
        let _ = std::fs::write(
            &path,
            serde_json::to_string(&Value::Object(current)).unwrap_or_default(),
        );
    }
}


// --------------------------------------------------- provider quotas ------
// Track every provider quota we can reach locally: GPT (Codex login),
// Claude (Claude Code OAuth), Gemini (Gemini CLI OAuth / Code Assist),
// OpenRouter and DeepSeek (API key in config). Tokens are read on this
// machine only, sent only to that provider, never printed.
fn quota_window(label: &str, used_percent: f64, resets_at: Option<Value>) -> Value {
    json!({
        "label": label,
        "used_percent": used_percent,
        "window_minutes": 0,
        "resets_at": resets_at.and_then(|v| parse_ts(&v)).map(format_local),
        "source": "live",
    })
}

fn apply_claude_quota(provider: &mut Provider, refresh: bool) {
    if !provider.rate_limits.is_empty() {
        return;
    }
    let base = match std::env::var("CLAUDE_CONFIG_DIR") {
        Ok(v) if !v.is_empty() => PathBuf::from(v),
        _ => home_dir().join(".claude"),
    };
    let cred_path = base.join(".credentials.json");
    let Ok(text) = std::fs::read_to_string(&cred_path) else {
        return;
    };
    let Ok(mut creds) = serde_json::from_str::<Value>(&text) else {
        return;
    };
    let query = |access: &str| -> Option<Value> {
        curl_json(
            "https://api.anthropic.com/api/oauth/usage",
            &[
                format!("Authorization: Bearer {access}"),
                "anthropic-beta: oauth-2025-04-20".to_string(),
                "Accept: application/json".to_string(),
            ],
        ).ok().filter(|v| v.get("five_hour").is_some())
    };
    let access = creds.get("claudeAiOauth")
        .and_then(|o| o.get("accessToken"))
        .and_then(|v| v.as_str()).unwrap_or("").to_string();
    let mut usage = if access.is_empty() { None } else {
        api_cache("claude-quota", refresh, || {
            query(&access).ok_or_else(|| "quota query failed".to_string())
        }).ok().filter(|v| v.get("five_hour").is_some())
    };
    if usage.is_none() {
        let refresh_token = creds.get("claudeAiOauth")
            .and_then(|o| o.get("refreshToken"))
            .and_then(|v| v.as_str()).unwrap_or("").to_string();
        if !refresh_token.is_empty()
            && token_refresh_gate("claude-quota", refresh) {
            let body = json!({
                "grant_type": "refresh_token",
                "refresh_token": refresh_token,
                "client_id": "9d1c250a-e61b-44d9-88ed-5944d1962f5e",
            }).to_string();
            if let Ok(resp) = curl_json_post(
                "https://console.anthropic.com/v1/oauth/token", &[], &body) {
                if let Some(new_access) = resp.get("access_token")
                    .and_then(|v| v.as_str()) {
                    if let Some(o) = creds.get_mut("claudeAiOauth")
                        .and_then(|o| o.as_object_mut()) {
                        o.insert("accessToken".into(), json!(new_access));
                        if let Some(rt) = resp.get("refresh_token")
                            .and_then(|v| v.as_str()) {
                            o.insert("refreshToken".into(), json!(rt));
                        }
                        if let Some(exp) = resp.get("expires_in")
                            .and_then(|v| v.as_i64()) {
                            o.insert("expiresAt".into(),
                                json!((now_epoch() + exp) * 1000));
                        }
                    }
                    if let Ok(serialized) = serde_json::to_string_pretty(&creds) {
                        let _ = std::fs::write(&cred_path, serialized);
                        #[cfg(unix)]
                        {
                            use std::os::unix::fs::PermissionsExt;
                            let _ = std::fs::set_permissions(&cred_path,
                                std::fs::Permissions::from_mode(0o600));
                        }
                    }
                    usage = query(new_access);
                    if let Some(u) = &usage {
                        cache_api_data("claude-quota", u);
                    }
                } else {
                    eprintln!("tokensteve: claude token refresh rejected");
                }
            }
        }
    }
    let Some(usage) = usage else { return; };
    for (key, label) in [("five_hour", "5 小時"), ("seven_day", "每週")] {
        if let Some(window) = usage.get(key) {
            if window.is_object() {
                provider.rate_limits.push(quota_window(
                    label,
                    window
                        .get("utilization")
                        .and_then(|v| v.as_f64())
                        .unwrap_or(0.0),
                    window.get("resets_at").cloned(),
                ));
            }
        }
    }
    if !provider.rate_limits.is_empty() && provider.status != "ok" {
        provider.status = "ok".into();
        provider.note = "Claude 訂閱額度（Claude Code 登入）".into();
    }
}

fn curl_json_post(url: &str, headers: &[String], body: &str) -> Result<Value, String> {
    let mut all = headers.to_vec();
    all.push("Content-Type: application/json".to_string());
    // Reuse curl_json config plumbing via a data field in headers is not
    // possible; do a dedicated call with body on stdin config + data.
    let mut config = format!(
        "url = \"{}\"\nsilent\nconnect-timeout = 3\nmax-time = 6\ndata = \"{}\"\n",
        url.replace('"', ""),
        body.replace('\\', "\\\\").replace('"', "\\\"")
    );
    for header in &all {
        config.push_str(&format!(
            "header = \"{}\"\n",
            header.replace('\\', "\\\\").replace('"', "\\\"")
        ));
    }
    config.push_str("write-out = \"\\n%{http_code}\"\n");
    let mut child = Command::new("curl")
        .args(["-K", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "curl unavailable".to_string())?;
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(config.as_bytes());
    }
    let mut stdout = String::new();
    if let Some(mut out) = child.stdout.take() {
        let _ = out.read_to_string(&mut stdout);
    }
    let _ = child.wait();
    let (resp, code) = match stdout.rfind('\n') {
        Some(idx) => (&stdout[..idx], stdout[idx + 1..].trim()),
        None => (stdout.as_str(), ""),
    };
    if code != "200" {
        return Err(format!("HTTP {code}"));
    }
    serde_json::from_str(resp).map_err(|_| "invalid JSON".to_string())
}

fn apply_gemini_quota(provider: &mut Provider, refresh: bool) {
    if !provider.rate_limits.is_empty() {
        return;
    }
    let path = home_dir().join(".gemini").join("oauth_creds.json");
    let Ok(text) = std::fs::read_to_string(&path) else {
        return;
    };
    let Ok(mut creds) = serde_json::from_str::<Value>(&text) else {
        return;
    };
    let query = |access: &str| -> Option<Value> {
        let headers = vec![
            format!("Authorization: Bearer {access}"),
            "Accept: application/json".to_string(),
        ];
        let load = curl_json_post(
            "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
            &headers,
            "{\"metadata\":{\"ideType\":\"IDE_UNSPECIFIED\",\"platform\":\"PLATFORM_UNSPECIFIED\",\"pluginType\":\"GEMINI\"}}",
        ).ok()?;
        let project = load.get("cloudaicompanionProject")
            .and_then(|v| v.as_str()).unwrap_or("").to_string();
        curl_json_post(
            "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota",
            &headers,
            &format!("{{\"project\":\"{project}\"}}"),
        ).ok().filter(|v| v.get("buckets").is_some())
    };
    let access = creds.get("access_token")
        .and_then(|v| v.as_str()).unwrap_or("").to_string();
    let mut quota = if access.is_empty() { None } else {
        api_cache("gemini-quota", refresh, || {
            query(&access).ok_or_else(|| "quota query failed".to_string())
        }).ok().filter(|v| v.get("buckets").is_some())
    };
    if quota.is_none() {
        let refresh_token = creds.get("refresh_token")
            .and_then(|v| v.as_str()).unwrap_or("").to_string();
        if !refresh_token.is_empty()
            && token_refresh_gate("gemini-quota", refresh) {
            let body = json!({
                "client_id": std::env::var("TOKENSTEVE_GEMINI_CLIENT_ID").unwrap_or_default(),
                "client_secret": std::env::var("TOKENSTEVE_GEMINI_CLIENT_SECRET").unwrap_or_default(),
                "grant_type": "refresh_token",
                "refresh_token": refresh_token,
            }).to_string();
            if let Ok(resp) = curl_json_post(
                "https://oauth2.googleapis.com/token", &[], &body) {
                if let Some(new_access) = resp.get("access_token")
                    .and_then(|v| v.as_str()) {
                    if let Some(o) = creds.as_object_mut() {
                        o.insert("access_token".into(), json!(new_access));
                        if let Some(exp) = resp.get("expires_in")
                            .and_then(|v| v.as_i64()) {
                            o.insert("expiry_date".into(),
                                json!((now_epoch() + exp) * 1000));
                        }
                    }
                    if let Ok(serialized) = serde_json::to_string_pretty(&creds) {
                        let _ = std::fs::write(&path, serialized);
                        #[cfg(unix)]
                        {
                            use std::os::unix::fs::PermissionsExt;
                            let _ = std::fs::set_permissions(&path,
                                std::fs::Permissions::from_mode(0o600));
                        }
                    }
                    quota = query(new_access);
                    if let Some(q) = &quota {
                        cache_api_data("gemini-quota", q);
                    }
                } else {
                    eprintln!("tokensteve: gemini token refresh rejected");
                }
            }
        }
    }
    let Some(quota) = quota else { return; };
    if let Some(buckets) = quota.get("buckets").and_then(|v| v.as_array()) {
        for bucket in buckets.iter().take(4) {
            let remaining = bucket
                .get("remainingFraction")
                .and_then(|v| v.as_f64())
                .unwrap_or(1.0);
            let model = str_field(bucket, "modelId");
            provider.rate_limits.push(quota_window(
                if model.is_empty() { "Gemini" } else { &model },
                (1.0 - remaining) * 100.0,
                bucket.get("resetTime").cloned(),
            ));
        }
    }
    if !provider.rate_limits.is_empty() && provider.status != "ok" {
        provider.status = "ok".into();
        provider.note = "Gemini Code Assist 額度（Gemini CLI 登入）".into();
    }
}

fn key_provider_quota(
    config: &Map<String, Value>,
    refresh: bool,
    id: &str,
    name: &str,
    config_key: &str,
    env_key: &str,
    url: &str,
) -> Option<Provider> {
    let key = std::env::var(env_key)
        .ok()
        .filter(|v| !v.is_empty())
        .or_else(|| {
            config
                .get(config_key)
                .and_then(|v| v.as_str())
                .filter(|v| !v.is_empty())
                .map(|s| s.to_string())
        })?;
    let mut provider = Provider::new(id, name, "API 額度／餘額");
    let result = api_cache(id, refresh, || {
        curl_json(
            url,
            &[
                format!("Authorization: Bearer {key}"),
                "Accept: application/json".to_string(),
            ],
        )
    });
    match result {
        Ok(data) => {
            provider.status = "ok".into();
            if id == "openrouter" {
                let inner = data.get("data").cloned().unwrap_or(Value::Null);
                let usage = inner.get("usage").and_then(|v| v.as_f64()).unwrap_or(0.0);
                let limit = inner.get("limit").and_then(|v| v.as_f64());
                provider.note = match limit {
                    Some(limit) if limit > 0.0 => {
                        provider.rate_limits.push(quota_window(
                            "額度",
                            usage / limit * 100.0,
                            None,
                        ));
                        format!("已用 ${usage:.2} / ${limit:.2}")
                    }
                    _ => format!("已用 ${usage:.2}（無上限）"),
                };
            } else if id == "deepseek" {
                if let Some(infos) = data.get("balance_infos").and_then(|v| v.as_array()) {
                    let parts: Vec<String> = infos
                        .iter()
                        .map(|info| {
                            format!(
                                "{} {}",
                                str_field(info, "currency"),
                                str_field(info, "total_balance")
                            )
                        })
                        .collect();
                    provider.note = format!("餘額 {}", parts.join(" · "));
                }
            }
        }
        Err(error) => {
            provider.status = "error".into();
            provider.note = format!("額度查詢失敗（{error}）");
        }
    }
    Some(provider)
}


// ------------------------------------------------------- provider ping ---
fn strip_jsonc(text: &str) -> String {
    let mut out = String::new();
    let mut chars = text.chars().peekable();
    let mut in_str = false;
    let mut escaped = false;
    while let Some(c) = chars.next() {
        if in_str {
            out.push(c);
            if escaped { escaped = false; }
            else if c == '\\' { escaped = true; }
            else if c == '"' { in_str = false; }
            continue;
        }
        match c {
            '"' => { in_str = true; out.push(c); }
            '/' if chars.peek() == Some(&'/') => {
                for n in chars.by_ref() { if n == '\n' { out.push('\n'); break; } }
            }
            '/' if chars.peek() == Some(&'*') => {
                chars.next();
                let mut prev = ' ';
                for n in chars.by_ref() {
                    if prev == '*' && n == '/' { break; }
                    prev = n;
                }
            }
            _ => out.push(c),
        }
    }
    // trailing commas
    let mut cleaned = String::new();
    let bytes: Vec<char> = out.chars().collect();
    for (i, c) in bytes.iter().enumerate() {
        if *c == ',' {
            let next = bytes[i + 1..].iter().find(|x| !x.is_whitespace());
            if matches!(next, Some('}') | Some(']')) { continue; }
        }
        cleaned.push(*c);
    }
    cleaned
}

fn ping_providers() -> i32 {
    let home = std::env::var("HOME").unwrap_or_default();
    let mut config = None;
    for name in ["opencode.jsonc", "opencode.json"] {
        let path = format!("{home}/.config/opencode/{name}");
        if let Ok(text) = std::fs::read_to_string(&path) {
            config = serde_json::from_str::<Value>(&strip_jsonc(&text)).ok();
            if config.is_some() { break; }
        }
    }
    let Some(config) = config else {
        println!("找不到或讀不懂 ~/.config/opencode/opencode.jsonc");
        return 1;
    };
    let empty = serde_json::Map::new();
    let providers = config.get("provider").and_then(|v| v.as_object())
        .unwrap_or(&empty);
    // Fallback: providers logged in via `opencode auth login` live in
    // ~/.local/share/opencode/auth.json, keyed by provider id.
    let mut auth_providers: Vec<(String, String, String)> = Vec::new();
    if providers.is_empty() {
        let known: &[(&str, &str)] = &[
            ("nvidia", "https://integrate.api.nvidia.com/v1"),
            ("openrouter", "https://openrouter.ai/api/v1"),
            ("deepseek", "https://api.deepseek.com"),
            ("openai", "https://api.openai.com/v1"),
            ("anthropic", "https://api.anthropic.com"),
            ("google", "https://generativelanguage.googleapis.com"),
            ("groq", "https://api.groq.com/openai/v1"),
            ("xai", "https://api.x.ai/v1"),
            ("mistral", "https://api.mistral.ai/v1"),
            ("together", "https://api.together.xyz/v1"),
            ("fireworks", "https://api.fireworks.ai/inference/v1"),
            ("cerebras", "https://api.cerebras.ai/v1"),
            ("huggingface", "https://router.huggingface.co/v1"),
            ("opencode", "https://opencode.ai/zen/v1"),
            ("github-copilot", "https://api.githubcopilot.com"),
            ("cloudflare", "https://api.cloudflare.com/client/v4"),
            ("linear", "https://api.linear.app"),
        ];
        for path in [format!("{home}/.local/share/opencode/auth.json"),
                     format!("{home}/.config/opencode/auth.json")] {
            if let Ok(text) = std::fs::read_to_string(&path) {
                if let Ok(v) = serde_json::from_str::<Value>(&text) {
                    if let Some(obj) = v.as_object() {
                        for (id, entry) in obj {
                            let key = entry.get("key")
                                .and_then(|k| k.as_str()).unwrap_or("");
                            let base = known.iter()
                                .find(|(k, _)| k.eq_ignore_ascii_case(id))
                                .map(|(_, b)| *b).unwrap_or("");
                            auth_providers.push((
                                id.clone(), base.to_string(), key.to_string()));
                        }
                    }
                }
                if !auth_providers.is_empty() { break; }
            }
        }
        if auth_providers.is_empty() {
            // Newer OpenCode stores credentials in its DB credential table.
            let db = format!("{home}/.local/share/opencode/opencode.db");
            if let Ok(out) = std::process::Command::new("sqlite3")
                .args(["-readonly", "-json", &db,
                       "SELECT integration_id, label, value FROM credential"])
                .output()
            {
                if let Ok(rows) = serde_json::from_slice::<Vec<Value>>(&out.stdout) {
                    for row in rows {
                        let id = row.get("integration_id")
                            .and_then(|v| v.as_str()).unwrap_or("");
                        let value = row.get("value")
                            .and_then(|v| v.as_str()).unwrap_or("");
                        // value may be JSON {key:...} or the raw key
                        let key = serde_json::from_str::<Value>(value).ok()
                            .and_then(|v| v.get("key")
                                .and_then(|k| k.as_str()).map(|k| k.to_string()))
                            .unwrap_or_else(|| value.to_string());
                        let base = known.iter()
                            .find(|(k, _)| k.eq_ignore_ascii_case(id))
                            .map(|(_, b)| *b).unwrap_or("");
                        if !id.is_empty() && !id.starts_with("mcp_") {
                            auth_providers.push((
                                id.to_string(), base.to_string(), key));
                        }
                    }
                }
            }
        }
        if auth_providers.is_empty() {
            println!("設定檔沒有 provider 區塊，auth.json 與 DB 也找不到登入的 provider");
            println!("先跑 opencode auth list 看你登入了哪些");
            return 1;
        }
    }
    println!("OpenCode provider 連線檢查（每個最多等 6 秒）");
    println!("{:<24} {:<10} {:<8} {}", "provider", "狀態", "耗時", "baseURL");
    for (name, spec) in providers {
        let options = spec.get("options");
        let base = options.and_then(|o| o.get("baseURL"))
            .and_then(|v| v.as_str()).unwrap_or("");
        if base.is_empty() {
            println!("{:<24} {:<10} {:<8} {}", name, "內建", "-", "(無 baseURL，官方 provider)");
            continue;
        }
        let mut key = options.and_then(|o| o.get("apiKey"))
            .and_then(|v| v.as_str()).unwrap_or("").to_string();
        if let Some(var) = key.strip_prefix("{env:").and_then(|v| v.strip_suffix('}')) {
            key = std::env::var(var).unwrap_or_default();
        }
        let url = format!("{}/models", base.trim_end_matches('/'));
        let mut cmd = std::process::Command::new("curl");
        cmd.args(["-s", "-o", "/dev/null", "-m", "6",
                  "-w", "%{http_code} %{time_total}"]);
        if !key.is_empty() {
            cmd.args(["-H", &format!("Authorization: Bearer {key}")]);
        }
        cmd.arg(&url);
        match cmd.output() {
            Ok(out) => {
                let text = String::from_utf8_lossy(&out.stdout).to_string();
                let mut parts = text.split_whitespace();
                let code = parts.next().unwrap_or("000");
                let secs = parts.next().unwrap_or("-");
                let status = match code {
                    "200" => "OK",
                    "401" | "403" => "key 問題",
                    "000" => "連不上/逾時",
                    _ => "有回應",
                };
                println!("{:<24} {:<10} {:<8} {}", name, status,
                         format!("{secs}s"), base);
            }
            Err(e) => println!("{:<24} {:<10} {:<8} {}", name, "錯誤", "-", e),
        }
    }
    for (name, base, key) in &auth_providers {
        if base.is_empty() {
            println!("{:<24} {:<10} {:<8} {}", name, "未知", "-", "(不知 baseURL，跳過)");
            continue;
        }
        let url = format!("{}/models", base.trim_end_matches('/'));
        let mut cmd = std::process::Command::new("curl");
        cmd.args(["-s", "-o", "/dev/null", "-m", "6",
                  "-w", "%{http_code} %{time_total}"]);
        if !key.is_empty() {
            cmd.args(["-H", &format!("Authorization: Bearer {key}")]);
        }
        cmd.arg(&url);
        match cmd.output() {
            Ok(out) => {
                let text = String::from_utf8_lossy(&out.stdout).to_string();
                let mut parts = text.split_whitespace();
                let code = parts.next().unwrap_or("000");
                let secs = parts.next().unwrap_or("-");
                let status = match code {
                    "200" => "OK",
                    "401" | "403" => "key 問題",
                    "000" => "連不上/逾時",
                    _ => "有回應",
                };
                println!("{:<24} {:<10} {:<8} {}", name, status,
                         format!("{secs}s"), base);
            }
            Err(e) => println!("{:<24} {:<10} {:<8} {}", name, "錯誤", "-", e),
        }
    }
    println!("\n連不上/逾時的那家，就是 OpenCode 會卡住工作的來源。");
    0
}


// --------------------------------------------------------- local models ---
fn local_status(refresh: bool) -> Value {
    // nvidia-smi + Ollama probe at most every 30s, not every poll.
    api_cache_ttl("local-status", refresh, 30, || Ok(local_status_uncached()))
        .unwrap_or(Value::Null)
}

fn local_status_uncached() -> Value {
    // RAM from /proc/meminfo
    let mut ram_total = 0u64;
    let mut ram_avail = 0u64;
    if let Ok(text) = std::fs::read_to_string("/proc/meminfo") {
        for line in text.lines() {
            let mut parts = line.split_whitespace();
            match (parts.next(), parts.next()) {
                (Some("MemTotal:"), Some(v)) => ram_total = v.parse().unwrap_or(0) * 1024,
                (Some("MemAvailable:"), Some(v)) => ram_avail = v.parse().unwrap_or(0) * 1024,
                _ => {}
            }
        }
    }
    // GPU (nvidia-smi) and Ollama probes run in parallel below.
    let (gpu, models) = std::thread::scope(|scope| {
        let gpu_handle = scope.spawn(|| {
    let mut gpu = json!(null);
    if let Ok(out) = std::process::Command::new("nvidia-smi")
        .args(["--query-gpu=name,memory.used,memory.total,utilization.gpu",
               "--format=csv,noheader,nounits"])
        .output()
    {
        let text = String::from_utf8_lossy(&out.stdout).to_string();
        if let Some(line) = text.lines().next() {
            let f: Vec<&str> = line.split(',').map(|x| x.trim()).collect();
            if f.len() >= 4 {
                gpu = json!({
                    "name": f[0],
                    "vram_used_mb": f[1].parse::<u64>().unwrap_or(0),
                    "vram_total_mb": f[2].parse::<u64>().unwrap_or(0),
                    "util_percent": f[3].parse::<u64>().unwrap_or(0),
                });
            }
        }
    }
    gpu
        });
        let models_handle = scope.spawn(|| {
    let mut models = Vec::new();
    // Raw loopback HTTP instead of spawning curl every expanded poll.
    let ollama_body = (|| -> Option<String> {
        use std::net::TcpStream;
        let addr = "127.0.0.1:11434".parse().ok()?;
        let mut stream = TcpStream::connect_timeout(
            &addr, std::time::Duration::from_millis(300)).ok()?;
        let _ = stream.set_read_timeout(
            Some(std::time::Duration::from_millis(700)));
        stream.write_all(
            b"GET /api/ps HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
        ).ok()?;
        let mut raw = String::new();
        stream.read_to_string(&mut raw).ok()?;
        let (head, body) = raw.split_once("\r\n\r\n")?;
        if !head.contains(" 200") {
            return None;
        }
        if head.to_ascii_lowercase().contains("transfer-encoding: chunked") {
            let mut out = String::new();
            let mut rest = body;
            loop {
                let (size_line, tail) = rest.split_once("\r\n")?;
                let size = usize::from_str_radix(size_line.trim(), 16).ok()?;
                if size == 0 {
                    break;
                }
                out.push_str(tail.get(..size)?);
                rest = tail.get(size + 2..)?;
            }
            Some(out)
        } else {
            Some(body.to_string())
        }
    })();
    if let Some(body) = ollama_body {
        if let Ok(v) = serde_json::from_str::<Value>(&body) {
            if let Some(list) = v.get("models").and_then(|m| m.as_array()) {
                for m in list {
                    models.push(json!({
                        "name": m.get("name").and_then(|x| x.as_str()).unwrap_or(""),
                        "size_vram": m.get("size_vram").and_then(|x| x.as_u64()).unwrap_or(0),
                        "expires_at": m.get("expires_at").and_then(|x| x.as_str()).unwrap_or(""),
                    }));
                }
            }
        }
    }
    models
        });
        (
            gpu_handle.join().unwrap_or_else(|_| json!(null)),
            models_handle.join().unwrap_or_default(),
        )
    });
    json!({
        "ram_total": ram_total,
        "ram_used": ram_total.saturating_sub(ram_avail),
        "gpu": gpu,
        "ollama_models": models,
    })
}

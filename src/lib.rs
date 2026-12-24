//! Infer TypeScript interfaces from a JSON body; lua/pollen/native.lua loads this through ffi.
//! lua/pollen/typescript.lua is the fallback and does the same: change both.
use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::{c_char, CString};

const MAX_DEPTH: usize = 1000; // same as vim.json.decode: a stack overflow would kill Neovim

enum Value {
    Null,
    Bool,
    Number,
    String,
    Array(Vec<Value>),
    Object(Vec<(usize, Value)>), // a key is its rank of first appearance in the text
}

struct Parser<'a> {
    text: &'a str,
    pos: usize,
    keys: HashMap<Cow<'a, str>, usize>,
}

/// Every method returns None when the text is not JSON.
impl<'a> Parser<'a> {
    fn peek(&self) -> Option<u8> {
        self.text.as_bytes().get(self.pos).copied()
    }

    fn skip_space(&mut self) {
        while let Some(b' ' | b'\n' | b'\r' | b'\t') = self.peek() {
            self.pos += 1;
        }
    }

    fn eat(&mut self, b: u8) -> Option<()> {
        self.skip_space();
        (self.peek()? == b).then(|| self.pos += 1)
    }

    fn hex4(&mut self) -> Option<u32> {
        let digits = self.text.get(self.pos..self.pos + 4)?;
        self.pos += 4;
        digits.bytes().try_fold(0, |n, b| Some(n * 16 + (b as char).to_digit(16)?))
    }

    fn escape(&mut self) -> Option<char> {
        let b = self.peek()?;
        self.pos += 1;
        Some(match b {
            b'"' | b'\\' | b'/' => b as char,
            b'b' => '\x08',
            b'f' => '\x0c',
            b'n' => '\n',
            b'r' => '\r',
            b't' => '\t',
            b'u' => {
                let hi = self.hex4()?;
                if (0xD800..0xDC00).contains(&hi) && self.text[self.pos..].starts_with("\\u") {
                    self.pos += 2;
                    let lo = self.hex4()?.checked_sub(0xDC00).filter(|lo| *lo < 0x400)?;
                    char::from_u32(0x10000 + ((hi - 0xD800) << 10) + lo)?
                } else {
                    char::from_u32(hi)?
                }
            }
            _ => return None,
        })
    }

    fn string(&mut self) -> Option<Cow<'a, str>> {
        self.eat(b'"')?;
        let text = self.text;
        let mut out = Cow::Borrowed("");
        loop {
            let start = self.pos;
            while !matches!(self.peek()?, b'"' | b'\\') {
                self.pos += 1;
            }
            out += &text[start..self.pos];
            self.pos += 1;
            if text.as_bytes()[self.pos - 1] == b'"' {
                return Some(out);
            }
            let c = self.escape()?;
            out.to_mut().push(c);
        }
    }

    fn value(&mut self, depth: usize) -> Option<Value> {
        if depth > MAX_DEPTH {
            return None;
        }
        self.skip_space();
        match self.peek()? {
            b'"' => self.string().map(|_| Value::String),
            b'[' => {
                self.pos += 1;
                let mut items = Vec::new();
                if self.eat(b']').is_none() {
                    loop {
                        items.push(self.value(depth + 1)?);
                        if self.eat(b',').is_none() {
                            break;
                        }
                    }
                    self.eat(b']')?;
                }
                Some(Value::Array(items))
            }
            b'{' => {
                self.pos += 1;
                let mut fields = Vec::new();
                if self.eat(b'}').is_none() {
                    loop {
                        let key = self.string()?;
                        self.eat(b':')?;
                        let rank = self.keys.len();
                        let rank = *self.keys.entry(key).or_insert(rank);
                        fields.push((rank, self.value(depth + 1)?));
                        if self.eat(b',').is_none() {
                            break;
                        }
                    }
                    self.eat(b'}')?;
                }
                Some(Value::Object(fields))
            }
            _ => {
                let start = self.pos;
                while let Some(b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'+' | b'-' | b'.') = self.peek() {
                    self.pos += 1;
                }
                match &self.text[start..self.pos] {
                    "null" => Some(Value::Null),
                    "true" | "false" => Some(Value::Bool),
                    // lets NaN and Infinity through, as vim.json.decode does
                    number => number.parse::<f64>().ok().map(|_| Value::Number),
                }
            }
        }
    }
}

fn pascal(s: &str) -> String {
    let mut out = String::new();
    for word in s.split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()) {
        out.push(word.as_bytes()[0].to_ascii_uppercase() as char);
        out.push_str(&word[1..]);
    }
    if !out.starts_with(|c: char| c.is_ascii_alphabetic()) {
        out.insert(0, '_');
    }
    out
}

fn singular(name: &str) -> String {
    if let Some(stem) = name.strip_suffix("ies") {
        return format!("{stem}y");
    }
    match name.strip_suffix('s') {
        Some(stem) if !stem.is_empty() && !stem.ends_with(['s', 'u', 'i']) => stem.to_string(),
        _ => format!("{name}Item"),
    }
}

fn property(key: &str) -> Cow<'_, str> {
    let ident = |c: char| c.is_ascii_alphanumeric() || c == '_' || c == '$';
    if !key.is_empty() && key.chars().all(ident) && !key.starts_with(|c: char| c.is_ascii_digit()) {
        return key.into();
    }
    let mut out = String::from("\"");
    for c in key.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\x08' => out.push_str("\\b"),
            '\x0c' => out.push_str("\\f"),
            '\0'..='\x1f' | '\x7f' => out.push_str(&format!("\\u{:04x}", c as u32)),
            _ => out.push(c),
        }
    }
    out.push('"');
    out.into()
}

struct Generator<'a> {
    keys: Vec<Cow<'a, str>>,
    decls: Vec<String>,
    by_shape: HashMap<String, String>,
    taken: HashSet<String>,
}

impl Generator<'_> {
    /// Declares one interface for `objs`, merged; returns its name.
    fn interface(&mut self, objs: &[&[(usize, Value)]], mut name: String, is_root: bool) -> String {
        // sorted by key rank; the object index lets the last of duplicate keys win
        let mut fields: BTreeMap<usize, (usize, Vec<&Value>)> = BTreeMap::new();
        for (i, obj) in objs.iter().enumerate() {
            for (key, v) in obj.iter() {
                let (last, values) = fields.entry(*key).or_insert((usize::MAX, Vec::new()));
                if *last == i {
                    values.pop();
                }
                *last = i;
                values.push(v);
            }
        }
        if fields.is_empty() && !is_root {
            return "Record<string, unknown>".into();
        }
        let slot = self.decls.len(); // parents are declared before their children
        self.decls.push(String::new());
        let mut shape = String::new();
        for (key, (_, values)) in &fields {
            let key = self.keys[*key].clone();
            let optional = if values.len() < objs.len() { "?" } else { "" };
            let ty = self.type_of(values, pascal(&key));
            shape += &format!("  {}{optional}: {ty};\n", property(&key));
        }
        if !is_root {
            if let Some(shared) = self.by_shape.get(&shape) {
                return shared.clone();
            }
            let base = name.clone();
            let mut i = 2;
            while self.taken.contains(&name) {
                name = format!("{base}{i}");
                i += 1;
            }
            self.taken.insert(name.clone());
            self.by_shape.insert(shape.clone(), name.clone());
        }
        self.decls[slot] = format!("export interface {name} {{\n{shape}}}\n");
        name
    }

    /// One type covering every value in `values`.
    fn type_of(&mut self, values: &[&Value], name: String) -> String {
        let (mut objs, mut items, mut has_list) = (Vec::new(), Vec::new(), false);
        let (mut string, mut number, mut boolean, mut null) = (false, false, false, false);
        for v in values {
            match v {
                Value::Object(fields) => objs.push(fields.as_slice()),
                Value::Array(list) => {
                    has_list = true;
                    items.extend(list);
                }
                Value::String => string = true,
                Value::Number => number = true,
                Value::Bool => boolean = true,
                Value::Null => null = true,
            }
        }
        let mut types = Vec::new();
        if !objs.is_empty() {
            types.push(self.interface(&objs, name.clone(), false));
        }
        if has_list {
            let item = if items.is_empty() { "unknown".into() } else { self.type_of(&items, singular(&name)) };
            types.push(if item.contains(" | ") { format!("({item})[]") } else { format!("{item}[]") });
        }
        for (seen, ty) in [(string, "string"), (number, "number"), (boolean, "boolean"), (null, "null")] {
            if seen {
                types.push(ty.into());
            }
        }
        types.join(" | ")
    }
}

/// Declares `root` (made PascalCase) and one interface per nested object. Objects of the same array
/// are merged (a key missing in some is optional); identical shapes share one interface.
/// None when `text` is not JSON.
fn generate(text: &str, root: &str) -> Option<String> {
    let mut parser = Parser { text, pos: 0, keys: HashMap::new() };
    let value = parser.value(1)?;
    parser.skip_space();
    if parser.pos < text.len() {
        return None;
    }
    let mut keys = vec![Cow::Borrowed(""); parser.keys.len()];
    for (key, rank) in parser.keys {
        keys[rank] = key;
    }
    let root = pascal(root);
    let taken = HashSet::from([root.clone(), "Record".into()]);
    let mut g = Generator { keys, decls: Vec::new(), by_shape: HashMap::new(), taken };
    if let Value::Object(fields) = &value {
        g.interface(&[fields], root, true);
    } else {
        let alias = g.type_of(&[&value], root.clone());
        g.decls.insert(0, format!("export type {root} = {alias};\n"));
    }
    g.decls.retain(|d| !d.is_empty()); // slots of shapes that were already declared
    let mut out = g.decls.join("\n");
    out.pop(); // trailing newline
    Some(out)
}

thread_local!(static RESULT: RefCell<CString> = RefCell::default());

/// The declarations, valid until the next call; NULL when `text` is not JSON.
///
/// # Safety
/// `text` and `root` must point to `text_len` and `root_len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn pollen_typescript(text: *const u8, text_len: usize, root: *const u8, root_len: usize) -> *const c_char {
    let text = String::from_utf8_lossy(std::slice::from_raw_parts(text, text_len));
    let root = String::from_utf8_lossy(std::slice::from_raw_parts(root, root_len));
    // a panic must not unwind into Neovim
    let out = std::panic::catch_unwind(|| CString::new(generate(&text, &root)?).ok()).ok().flatten();
    out.map_or(std::ptr::null(), |s| {
        RESULT.with(|r| {
            *r.borrow_mut() = s;
            r.borrow().as_ptr()
        })
    })
}

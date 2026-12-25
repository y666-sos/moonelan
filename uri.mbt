///|
/// EAF's seven xs:anyURI attributes are URI *references*, not absolute URLs.
/// Check the lexical structure after XML whitespace collapse. Do not resolve,
/// decode or rewrite the original Unicode text (including spaces in filenames).
fn check_uri_attribute(name : String, value : String) -> Unit raise EafError {
  match name {
    "MEDIA_URL"
    | "RELATIVE_MEDIA_URL"
    | "EXTRACTED_FROM"
    | "LINK_URL"
    | "RELATIVE_LINK_URL"
    | "ASSOCIATED_WITH"
    | "LICENSE_URL" => {
      guard uri_reference(schema_token(value).to_array()) else {
        raise Invalid("invalid URI reference in \{name}")
      }
    }
    _ => ()
  }
}

///|
fn uri_reference(s : Array[Char]) -> Bool {
  let n = s.length()
  let mut start = 0
  for i, c in s {
    if c == '/' || c == '?' || c == '#' {
      break
    }
    if c == ':' {
      // A colon in the first segment is only legal after a scheme.
      guard i > 0 && s[0].is_ascii_alphabetic() else { return false }
      for j in 1..<i {
        let ch = s[j]
        guard ch.is_ascii_alphabetic() ||
          ch.is_ascii_digit() ||
          ch == '+' ||
          ch == '-' ||
          ch == '.' else {
          return false
        }
      }
      start = i + 1
      break
    }
  }
  let mut pos = start
  if pos + 1 < n && s[pos] == '/' && s[pos + 1] == '/' {
    pos = authority_end(s, pos + 2)
    guard pos >= 0 else { return false }
  }
  let mut fragment = false
  for j in pos..<n {
    match s[j] {
      '#' => {
        guard !fragment else { return false }
        fragment = true
      }
      '%' => if !uri_escape(s, j) { return false }
      '[' | ']' if !fragment => return false
      _ => ()
    }
  }
  true
}

///|
fn uri_escape(s : Array[Char], i : Int32) -> Bool {
  i + 2 < s.length() &&
  s[i + 1].is_ascii_hexdigit() &&
  s[i + 2].is_ascii_hexdigit()
}

///|
/// Return the first path/query/fragment position, or -1 for invalid authority.
/// Only a host can be bracketed. Treat that literal as opaque, as the pinned
/// schema reader does; this is not a network address or reachability check.
fn authority_end(s : Array[Char], start : Int32) -> Int32 {
  let n = s.length()
  let mut host = start
  for j in start..<n {
    match s[j] {
      '/' | '?' | '#' | '[' | ']' => break
      '@' => {
        host = j + 1
        break
      }
      '%' => if !uri_escape(s, j) { return -1 }
      _ => ()
    }
  }
  let mut i = host
  if i < n && s[i] == '[' {
    while i < n && s[i] != ']' {
      i += 1
    }
    guard i < n else { return -1 }
    i += 1
  } else {
    while i < n {
      match s[i] {
        '/' | '?' | '#' | ':' => break
        '[' | ']' | '@' => return -1
        '%' => if !uri_escape(s, i) { return -1 }
        _ => ()
      }
      i += 1
    }
  }
  if i < n && s[i] == ':' {
    // Match the independent XML reader's signed integer port domain.
    i += 1
    guard i < n && s[i].is_ascii_digit() else { return -1 }
    let mut port = 0L
    while i < n && s[i].is_ascii_digit() {
      port = port * 10L + (s[i].to_int() - 48).to_int64()
      guard port <= 2147483647L else { return -1 }
      i += 1
    }
  }
  guard i == n || s[i] == '/' || s[i] == '?' || s[i] == '#' else { return -1 }
  i
}

///|
/// Unlike xs:anyURI filenames, XML namespace names are literal URI references:
/// no whitespace folding or implicit escaping before namespace resolution.
fn namespace_uri(value : String) -> Bool {
  let chars = value.to_array()
  guard !chars.is_empty() else { return false }
  for c in chars {
    if c < '!' || c > '~' {
      return false
    }
    match c {
      '"' | '<' | '>' | '\\' | '^' | '`' | '{' | '|' | '}' => return false
      _ => ()
    }
  }
  uri_reference(chars)
}

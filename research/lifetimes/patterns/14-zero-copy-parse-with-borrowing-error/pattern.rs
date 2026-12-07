pub struct Record<'a> {
    pub name: &'a str,
    pub email: &'a str,
}

pub struct ParseError<'a> {
    pub line: &'a str,
    pub reason: &'static str,
}

pub fn parse_record<'a>(line: &'a str) -> Result<Record<'a>, ParseError<'a>> {
    let (name, email) = line
        .split_once(',')
        .ok_or(ParseError { line, reason: "missing comma" })?;
    Ok(Record { name, email })
}

pub fn parse_all<'a>(text: &'a str) -> Result<Vec<Record<'a>>, ParseError<'a>> {
    text.lines().map(parse_record).collect()
}

pub fn count_valid(text: &str) -> Result<usize, String> {
    let records = parse_all(text).map_err(|error| format!("{}: {}", error.reason, error.line))?;
    Ok(records.len())
}

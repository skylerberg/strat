use std::borrow::Cow;

pub fn escape<'a>(input: &'a str) -> Cow<'a, str> {
    if input.contains('<') {
        Cow::Owned(input.replace('<', "&lt;"))
    } else {
        Cow::Borrowed(input)
    }
}

pub fn escape_all<'a>(inputs: &'a [String]) -> Vec<Cow<'a, str>> {
    inputs.iter().map(|input| escape(input)).collect()
}

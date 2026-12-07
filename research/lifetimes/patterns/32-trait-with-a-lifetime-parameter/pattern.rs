pub trait FromInput<'a>: Sized {
    fn from_input(input: &'a str) -> Option<Self>;
}

pub struct Field<'a> {
    pub key: &'a str,
    pub value: &'a str,
}

impl<'a> FromInput<'a> for Field<'a> {
    fn from_input(input: &'a str) -> Option<Self> {
        let (key, value) = input.split_once('=')?;
        Some(Field { key, value })
    }
}

impl<'a> FromInput<'a> for u64 {
    fn from_input(input: &'a str) -> Option<Self> {
        input.trim().parse().ok()
    }
}

pub fn parse_lines<'a, T: FromInput<'a>>(text: &'a str) -> Vec<T> {
    text.lines().filter_map(T::from_input).collect()
}

pub fn keys(text: &str) -> Vec<&str> {
    parse_lines::<Field>(text).into_iter().map(|field| field.key).collect()
}

pub struct Person {
    pub name: String,
    pub age: u32,
}

pub fn max_by_borrowed_key<'t, T, K: Ord + ?Sized>(
    items: &'t [T],
    key: impl for<'a> Fn(&'a T) -> &'a K,
) -> Option<&'t T> {
    let mut best: Option<&'t T> = None;
    for item in items {
        if best.map_or(true, |current| key(item) > key(current)) {
            best = Some(item);
        }
    }
    best
}

pub fn last_by_name(people: &[Person]) -> Option<&Person> {
    max_by_borrowed_key(people, |person| person.name.as_str())
}

pub struct NonEmpty<'a> {
    items: &'a [String],
    position: usize,
}

impl<'a> Iterator for NonEmpty<'a> {
    type Item = &'a String;

    fn next(&mut self) -> Option<&'a String> {
        while self.position < self.items.len() {
            let item = &self.items[self.position];
            self.position += 1;
            if !item.is_empty() {
                return Some(item);
            }
        }
        None
    }
}

pub fn non_empty(items: &[String]) -> NonEmpty<'_> {
    NonEmpty { items, position: 0 }
}

pub fn collect_non_empty(items: &[String]) -> Vec<&String> {
    let mut kept = Vec::new();
    let mut cursor = non_empty(items);
    while let Some(item) = cursor.next() {
        kept.push(item);
    }
    kept
}

pub struct Bag {
    items: Vec<String>,
}

impl<'a> IntoIterator for &'a Bag {
    type Item = &'a String;
    type IntoIter = std::slice::Iter<'a, String>;

    fn into_iter(self) -> Self::IntoIter {
        self.items.iter()
    }
}

pub fn longest_in(bag: &Bag) -> Option<&String> {
    let mut longest: Option<&String> = None;
    for item in bag {
        if longest.map_or(true, |current| item.len() > current.len()) {
            longest = Some(item);
        }
    }
    longest
}

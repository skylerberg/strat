pub struct Slot<'a, T> {
    value: &'a T,
    hits: u32,
}

impl<'a, T> Slot<'a, T> {
    pub fn get(&self) -> &'a T {
        self.value
    }
}

pub fn largest<'a, T: Ord>(items: &'a [T]) -> Option<Slot<'a, T>> {
    let mut best: Option<Slot<'a, T>> = None;
    for item in items {
        let replace = match &best {
            Some(slot) => item > slot.get(),
            None => true,
        };
        if replace {
            best = Some(Slot { value: item, hits: 0 });
        }
    }
    best
}

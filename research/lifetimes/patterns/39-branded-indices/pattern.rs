use std::marker::PhantomData;

type Brand<'id> = PhantomData<fn(&'id ()) -> &'id ()>;

#[derive(Clone, Copy)]
pub struct Index<'id> {
    value: usize,
    brand: Brand<'id>,
}

pub struct BrandedList<'id, T> {
    items: Vec<T>,
    brand: Brand<'id>,
}

pub fn with_list<T, R>(items: Vec<T>, body: impl for<'id> FnOnce(BrandedList<'id, T>) -> R) -> R {
    body(BrandedList { items, brand: PhantomData })
}

impl<'id, T> BrandedList<'id, T> {
    pub fn index(&self, value: usize) -> Option<Index<'id>> {
        (value < self.items.len()).then_some(Index { value, brand: PhantomData })
    }

    pub fn get(&self, index: Index<'id>) -> &T {
        unsafe { self.items.get_unchecked(index.value) }
    }
}

pub fn largest_selected(items: Vec<i64>, picks: &[usize]) -> Option<i64> {
    with_list(items, |list| {
        let chosen: Vec<Index<'_>> = picks.iter().filter_map(|&pick| list.index(pick)).collect();
        chosen.iter().map(|&index| *list.get(index)).max()
    })
}

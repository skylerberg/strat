pub trait LendingIterator {
    type Item<'a>
    where
        Self: 'a;

    fn next(&mut self) -> Option<Self::Item<'_>>;
}

pub struct WindowsMut<'t> {
    items: &'t mut [i64],
    start: usize,
}

impl<'t> LendingIterator for WindowsMut<'t> {
    type Item<'a> = &'a mut [i64] where Self: 'a;

    fn next(&mut self) -> Option<&mut [i64]> {
        let window = self.items.get_mut(self.start..self.start + 2)?;
        self.start += 1;
        Some(window)
    }
}

pub fn bubble(items: &mut [i64]) {
    let mut windows = WindowsMut { items, start: 0 };
    while let Some(window) = windows.next() {
        if window[0] > window[1] {
            window.swap(0, 1);
        }
    }
}

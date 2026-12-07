pub struct Node {
    value: i64,
    next: Option<Box<Node>>,
}

pub struct IterMut<'a> {
    next: Option<&'a mut Node>,
}

impl<'a> Iterator for IterMut<'a> {
    type Item = &'a mut i64;

    fn next(&mut self) -> Option<&'a mut i64> {
        self.next.take().map(|node| {
            self.next = node.next.as_deref_mut();
            &mut node.value
        })
    }
}

pub fn iter_mut(head: &mut Node) -> IterMut<'_> {
    IterMut { next: Some(head) }
}

pub fn halve_all(head: &mut Node) {
    for value in iter_mut(head) {
        *value /= 2;
    }
}

pub fn largest_two(head: &mut Node) -> Option<(&mut i64, &mut i64)> {
    let mut values: Vec<&mut i64> = iter_mut(head).collect();
    values.sort_by(|left, right| right.cmp(left));
    let mut drained = values.into_iter();
    Some((drained.next()?, drained.next()?))
}

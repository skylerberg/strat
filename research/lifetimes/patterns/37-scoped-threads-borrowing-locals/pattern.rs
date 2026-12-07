use std::thread::{Scope, ScopedJoinHandle};

fn spawn_largest<'scope, 'env>(scope: &'scope Scope<'scope, 'env>, values: &'env [i64]) -> ScopedJoinHandle<'scope, i64> {
    scope.spawn(move || values.iter().copied().max().unwrap_or(i64::MIN))
}

pub fn largest_of_each(left: &[i64], right: &[i64]) -> (i64, i64) {
    std::thread::scope(|scope| {
        let left_largest = spawn_largest(scope, left);
        let right_largest = spawn_largest(scope, right);
        (left_largest.join().unwrap(), right_largest.join().unwrap())
    })
}

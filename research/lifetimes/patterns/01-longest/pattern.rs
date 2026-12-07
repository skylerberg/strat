pub fn longest<'a>(left: &'a str, right: &'a str) -> &'a str {
    if left.len() > right.len() { left } else { right }
}

pub fn caller() -> usize {
    let first = String::from("alpha");
    let second = String::from("be");
    let winner = longest(&first, &second);
    winner.len()
}

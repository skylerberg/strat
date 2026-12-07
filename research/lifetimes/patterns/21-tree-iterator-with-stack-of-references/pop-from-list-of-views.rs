pub fn last_two(text: &str) -> Vec<&str> {
    let mut pending: Vec<&str> = text.lines().collect();
    let mut popped = Vec::new();
    if let Some(line) = pending.pop() {
        popped.push(line);
    }
    if let Some(line) = pending.pop() {
        popped.push(line);
    }
    popped
}

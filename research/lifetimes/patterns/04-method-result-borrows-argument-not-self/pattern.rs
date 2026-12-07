pub struct Searcher {
    needle: String,
    starts: Vec<usize>,
}

impl Searcher {
    pub fn find<'h>(&mut self, haystack: &'h str) -> Option<&'h str> {
        let offset = haystack.find(&self.needle)?;
        self.starts.push(offset);
        Some(&haystack[offset..offset + self.needle.len()])
    }
}

pub fn find_all<'h>(searcher: &mut Searcher, haystacks: &'h [String]) -> Vec<&'h str> {
    let mut found = Vec::new();
    for haystack in haystacks {
        if let Some(part) = searcher.find(haystack) {
            found.push(part);
        }
    }
    found
}

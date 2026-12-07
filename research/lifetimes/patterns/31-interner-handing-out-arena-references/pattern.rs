use std::cell::RefCell;
use std::collections::HashMap;

pub struct Arena {
    chunks: RefCell<Vec<Box<str>>>,
}

impl Arena {
    pub fn alloc<'a>(&'a self, text: &str) -> &'a str {
        let boxed: Box<str> = text.into();
        let pointer: *const str = &*boxed;
        self.chunks.borrow_mut().push(boxed);
        unsafe { &*pointer }
    }
}

pub struct Interner<'a> {
    arena: &'a Arena,
    ids: HashMap<&'a str, u32>,
    names: Vec<&'a str>,
}

impl<'a> Interner<'a> {
    pub fn intern(&mut self, text: &str) -> &'a str {
        if let Some(&id) = self.ids.get(text) {
            return self.names[id as usize];
        }
        let stored = self.arena.alloc(text);
        self.ids.insert(stored, self.names.len() as u32);
        self.names.push(stored);
        stored
    }
}

pub fn intern_all<'a>(interner: &mut Interner<'a>, words: &[String]) -> Vec<&'a str> {
    let mut interned = Vec::new();
    for word in words {
        interned.push(interner.intern(word));
    }
    interned
}

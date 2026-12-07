use std::any::Any;
use std::thread::JoinHandle;

pub struct Registry {
    values: Vec<Box<dyn Any>>,
}

impl Registry {
    pub fn register<T: Any + 'static>(&mut self, value: T) {
        self.values.push(Box::new(value));
    }
}

pub fn spawn_length(name: String) -> JoinHandle<usize> {
    std::thread::spawn(move || name.len())
}

pub struct Cache<T: 'static> {
    entries: Vec<T>,
}

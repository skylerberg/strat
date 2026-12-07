pub struct Bus<'a> {
    handlers: Vec<Box<dyn FnMut(&str) + 'a>>,
}

impl<'a> Bus<'a> {
    pub fn subscribe(&mut self, handler: impl FnMut(&str) + 'a) {
        self.handlers.push(Box::new(handler));
    }

    pub fn publish(&mut self, event: &str) {
        for handler in &mut self.handlers {
            handler(event);
        }
    }
}

pub fn run(prefix: &str) -> Vec<String> {
    let mut log = Vec::new();
    let mut count = 0;
    {
        let mut bus = Bus { handlers: Vec::new() };
        bus.subscribe(|event| log.push(format!("{prefix}{event}")));
        bus.subscribe(|_| count += 1);
        bus.publish("start");
        bus.publish("stop");
    }
    log.push(count.to_string());
    log
}

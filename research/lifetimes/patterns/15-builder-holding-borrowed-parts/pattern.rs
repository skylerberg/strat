pub struct Request<'a> {
    path: &'a str,
    headers: Vec<(&'a str, &'a str)>,
}

impl<'a> Request<'a> {
    pub fn new(path: &'a str) -> Self {
        Request { path, headers: Vec::new() }
    }

    pub fn header(mut self, name: &'a str, value: &'a str) -> Self {
        self.headers.push((name, value));
        self
    }
}

pub fn build<'a>(path: &'a str, token: &'a str) -> Request<'a> {
    Request::new(path).header("accept", "text/plain").header("authorization", token)
}

pub struct Emitter<'a> {
    out: &'a mut String,
    indent: usize,
}

impl<'a> Emitter<'a> {
    pub fn line(&mut self, text: &str) {
        for _ in 0..self.indent {
            self.out.push_str("  ");
        }
        self.out.push_str(text);
        self.out.push('\n');
    }

    pub fn nested(&mut self) -> Emitter<'_> {
        Emitter { out: self.out, indent: self.indent + 1 }
    }
}

pub fn render(out: &mut String) {
    let mut emitter = Emitter { out, indent: 0 };
    emitter.line("fn main() {");
    emitter.nested().line("body();");
    emitter.line("}");
}

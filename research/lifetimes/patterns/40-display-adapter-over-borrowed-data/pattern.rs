use std::fmt;

pub struct Listing<'a> {
    items: &'a [String],
    separator: &'a str,
}

impl fmt::Display for Listing<'_> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        for (position, item) in self.items.iter().enumerate() {
            if position > 0 {
                formatter.write_str(self.separator)?;
            }
            formatter.write_str(item)?;
        }
        Ok(())
    }
}

pub fn describe(items: &[String]) -> String {
    format!("items: {}", Listing { items, separator: ", " })
}

pub struct Person {
    pub name: String,
}

pub fn sort_by_name(people: &mut Vec<Person>) {
    people.sort_by_key(|person| &person.name);
}

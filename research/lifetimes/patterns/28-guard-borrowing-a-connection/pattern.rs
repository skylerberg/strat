pub struct Connection {
    pub log: Vec<String>,
}

pub struct Transaction<'c> {
    connection: &'c mut Connection,
    committed: bool,
}

impl Connection {
    pub fn transaction(&mut self) -> Transaction<'_> {
        self.log.push(String::from("BEGIN"));
        Transaction { connection: self, committed: false }
    }
}

impl<'c> Transaction<'c> {
    pub fn execute(&mut self, sql: &str) {
        self.connection.log.push(sql.to_string());
    }

    pub fn commit(mut self) {
        self.connection.log.push(String::from("COMMIT"));
        self.committed = true;
    }
}

impl Drop for Transaction<'_> {
    fn drop(&mut self) {
        if !self.committed {
            self.connection.log.push(String::from("ROLLBACK"));
        }
    }
}

pub fn transfer(connection: &mut Connection, amount: i64) -> Result<(), String> {
    let mut transaction = connection.transaction();
    transaction.execute("UPDATE accounts SET balance = balance - 1");
    if amount < 0 {
        return Err(String::from("negative amount"));
    }
    transaction.execute("UPDATE accounts SET balance = balance + 1");
    transaction.commit();
    Ok(())
}

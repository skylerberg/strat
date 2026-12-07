use std::future::Future;
use std::pin::Pin;

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + 'a>>;

pub struct Connection {
    pub log: Vec<String>,
}

pub async fn with_connection<R>(
    connection: &mut Connection,
    body: impl for<'c> FnOnce(&'c mut Connection) -> BoxFuture<'c, R>,
) -> R {
    connection.log.push(String::from("acquire"));
    let result = body(connection).await;
    connection.log.push(String::from("release"));
    result
}

pub async fn run(connection: &mut Connection) -> usize {
    with_connection(connection, |inner| {
        Box::pin(async move {
            inner.log.push(String::from("query"));
            inner.log.len()
        })
    })
    .await
}

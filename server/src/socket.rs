//! The WebSocket that clients ask over. It listens on this machine only.

use std::io;
use std::net::SocketAddr;
use std::sync::mpsc;

use futures_util::{SinkExt, StreamExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::runtime::Handle;
use tokio::sync::oneshot;
use tokio_tungstenite::accept_hdr_async_with_config;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::handshake::server::{
    ErrorResponse, Request as Upgrade, Response,
};
use tokio_tungstenite::tungstenite::http::StatusCode;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;

use crate::error::{Error, Result};
use crate::protocol::{Answer, MAX_REQUEST, Reply, Request, hello, read, reply_text};

const PATH: &str = "/buildex";

/// A request for the game loop to answer.
pub struct Call {
    pub request: Request,
    pub reply: oneshot::Sender<Result<Reply>>,
}

/// Serves clients on a port of this machine, until the runtime ends. Returns the address and the
/// requests. Those of one client come one at a time.
pub fn listen(runtime: &Handle, port: u16) -> io::Result<(SocketAddr, mpsc::Receiver<Call>)> {
    let listener = runtime.block_on(TcpListener::bind(("127.0.0.1", port)))?;
    let address = listener.local_addr()?;
    let (calls, requests) = mpsc::channel();
    runtime.spawn(async move {
        loop {
            match listener.accept().await {
                Ok((stream, _)) => {
                    let calls = calls.clone();
                    tokio::spawn(async move {
                        // A client that goes away needs no answer.
                        let _ = serve(stream, calls).await;
                    });
                }
                Err(error) => eprintln!("A client of the protocol couldn't connect: {error}"),
            }
        }
    });
    Ok((address, requests))
}

type Failure = Box<dyn std::error::Error + Send + Sync>;

async fn serve(stream: TcpStream, calls: mpsc::Sender<Call>) -> std::result::Result<(), Failure> {
    let config = WebSocketConfig::default()
        .max_message_size(Some(MAX_REQUEST))
        .max_frame_size(Some(MAX_REQUEST));
    let mut socket = accept_hdr_async_with_config(stream, check, Some(config)).await?;
    let mut has_world = false;
    while let Some(message) = socket.next().await {
        let text = match message? {
            Message::Text(text) => text,
            Message::Close(_) => break,
            _ => continue,
        };
        let (id, request) = tokio::task::spawn_blocking(move || read(&text)).await?;
        let answer = match request {
            Ok(Request::Other { op, params }) if op == "hello" => hello(&params).map(|result| {
                has_world = true;
                Answer {
                    result,
                    frames: Vec::new(),
                }
            }),
            Ok(_) if !has_world => Err(Error::new(
                "hello_required",
                "Send hello with a world before other requests.",
            )),
            Ok(request) => ask(request, &calls).await,
            Err(error) => Err(error),
        };
        let (result, frames) = match answer {
            Ok(Answer { result, frames }) => (Ok(result), frames),
            Err(error) => (Err(error), Vec::new()),
        };
        socket.feed(Message::text(reply_text(&id, &result))).await?;
        for frame in frames {
            socket.feed(Message::binary(frame)).await?;
        }
        socket.flush().await?;
    }
    Ok(())
}

/// Web pages can open sockets to this machine too, and say so in `Origin`.
#[allow(clippy::result_large_err, reason = "the callback's type")]
fn check(request: &Upgrade, response: Response) -> std::result::Result<Response, ErrorResponse> {
    let refuse = |status, why: &str| {
        let mut response = ErrorResponse::new(Some(why.to_owned()));
        *response.status_mut() = status;
        Err(response)
    };
    if request.headers().contains_key("origin") {
        return refuse(StatusCode::FORBIDDEN, "Not for web pages.");
    }
    if request.uri().path() != PATH {
        return refuse(StatusCode::NOT_FOUND, "Connect to /buildex.");
    }
    Ok(response)
}

async fn ask(request: Request, calls: &mpsc::Sender<Call>) -> Result<Answer> {
    let (reply, answer) = oneshot::channel();
    let stopping = || {
        Error::new(
            "server_stopping",
            "The server is stopping; reconnect when it is back.",
        )
    };
    calls
        .send(Call { request, reply })
        .map_err(|_| stopping())?;
    match answer.await.map_err(|_| stopping())?? {
        Reply::Now(result) => Ok(Answer {
            result,
            frames: Vec::new(),
        }),
        Reply::Later(work) => tokio::task::spawn_blocking(work)
            .await
            .unwrap_or_else(|error| {
                eprintln!("An answer failed: {error}");
                Err(Error::new(
                    "internal_error",
                    "The server failed; see its log.",
                ))
            }),
    }
}

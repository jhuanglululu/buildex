//! The protocol over its socket, answered by a game without players.

use std::net::Ipv4Addr;
use std::path::PathBuf;

use buildex_server::commands::dispatcher;
use buildex_server::game::{Game, Guests};
use buildex_server::memory::Records;
use buildex_server::player::Setting;
use buildex_server::protocol::new_id;
use buildex_server::saving::{Writer, load_all};
use buildex_server::socket::listen;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use simc::blocks::BlockBehavior;
use simc::data::BiomeId;
use simc::light::LightEngine;
use simc::proto::{Dimension, JoinConfig, LoginSettings, RegistriesBuilder};
use simc::sync::ChunkEncoder;
use simc::tokio::{Logins, Runtime};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message;

/// A folder that is gone after the test.
struct Folder(PathBuf);

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Sends the requests one after another on one connection to a new server, and returns the replies.
fn ask(requests: Vec<(&'static str, Value)>) -> Vec<Value> {
    let folder = Folder(std::env::temp_dir().join(format!("buildex-socket-{}", new_id())));
    let data = &folder.0;
    let (registries, tags) = RegistriesBuilder::vanilla().build();
    let (worlds, folders) = load_all(data, &registries).unwrap();
    let dimension = Dimension::overworld();
    let engine = LightEngine::new(&dimension, &registries).unwrap();
    let dark = ChunkEncoder::lit(&dimension, &registries, BiomeId::PLAINS, engine);
    let setting = Setting {
        encoder: ChunkEncoder::new(&dimension, &registries, BiomeId::PLAINS).unwrap(),
        dark: dark.unwrap(),
        rules: BlockBehavior::new(&registries, &tags).unwrap(),
        login: LoginSettings::default(),
        broken: Vec::new(),
        registries: registries.clone(),
    };
    let commands = dispatcher(&registries);
    let tags = tags.to_network(&registries).unwrap();
    let runtime = Runtime::new().unwrap();
    let config = JoinConfig {
        online_mode: false,
        ..JoinConfig::new(registries)
    };
    let mut logins = Logins::bind(runtime.handle(), (Ipv4Addr::LOCALHOST, 0), config).unwrap();
    let (address, calls) = listen(runtime.handle(), 0).unwrap();
    let records = Records::create(data).unwrap();
    let writer = Writer::new(data.clone(), folders, records.clone());
    let mut game = Game::new(worlds, setting, commands, writer, records, Guests(vec![]));

    let client = runtime.handle().spawn(async move {
        let url = format!("ws://{address}/buildex");
        let (mut socket, _) = connect_async(url).await.unwrap();
        let mut replies = Vec::new();
        for (op, params) in requests {
            let request = json!({"id": 1, "op": op, "params": params});
            let request = Message::text(request.to_string());
            socket.send(request).await.unwrap();
            let reply = socket.next().await.unwrap().unwrap();
            replies.push(serde_json::from_str(reply.to_text().unwrap()).unwrap());
        }
        replies
    });
    game.run(&mut logins, &tags, &calls, || client.is_finished());
    runtime.block_on(client).unwrap()
}

#[test]
fn a_client_without_a_world_can_only_list_and_create_worlds() {
    let replies = ask(vec![
        ("world_list", json!({})),
        ("hello", json!({"protocol": 2})),
        ("world_list", json!({})),
        ("region_list", json!({})),
        ("world_create", json!({"name": "sky", "kind": "void"})),
        ("hello", json!({"protocol": 2, "world": "sky"})),
        ("worktree_list", json!({})),
        ("hello", json!({"protocol": 2, "world": null})),
        ("worktree_list", json!({})),
        ("hello", json!({"protocol": 2, "world": "nowhere"})),
    ]);
    let codes: Vec<&str> = (replies.iter())
        .map(|reply| reply["error"]["code"].as_str().unwrap_or("ok"))
        .collect();
    assert_eq!(
        codes,
        [
            "hello_required",
            "ok",
            "ok",
            "invalid_params",
            "ok",
            "ok",
            "ok",
            "ok",
            "invalid_params",
            "world_not_found",
        ]
    );
    let hello = &replies[1]["result"];
    assert_eq!(hello.get("world"), None);
    assert_eq!(hello["worlds"], json!(["world"]));
    assert_eq!(replies[5]["result"]["world"]["name"], "sky");
}

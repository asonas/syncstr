#[derive(clap::Parser)]
#[command(version, about = "Headless Syncstr node and HTTPS client")]
struct Cli {
    #[command(subcommand)]
    command: crate::Command,
}

fn configure_http(
    builder: &mut hyper_util::server::conn::auto::Builder<hyper_util::rt::TokioExecutor>,
) {
    builder
        .http1()
        .timer(hyper_util::rt::TokioTimer::new())
        .header_read_timeout(std::time::Duration::from_secs(10))
        .max_buf_size(16384);
}

fn loopback_address(value: &str) -> anyhow::Result<std::net::SocketAddr> {
    let address: std::net::SocketAddr = value.parse()?;
    anyhow::ensure!(
        address.ip().is_loopback(),
        "the listen address must be a loopback address"
    );
    Ok(address)
}

fn host_origin(value: &str) -> anyhow::Result<String> {
    let error = "expected an HTTPS origin without a path, query, fragment or user info";
    let (scheme, authority) = value
        .split_once("://")
        .ok_or_else(|| anyhow::anyhow!(error))?;
    anyhow::ensure!(
        scheme.eq_ignore_ascii_case("https")
            && !authority.contains(['/', '?', '#', '@', '\\'])
            && !value.chars().any(char::is_whitespace),
        error
    );
    let url = reqwest::Url::parse(value)?;
    anyhow::ensure!(url.has_host(), error);
    Ok(url.origin().ascii_serialization())
}

async fn wait_for_shutdown() {
    #[cfg(unix)]
    {
        let mut terminate =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                .expect("install terminate handler");
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = terminate.recv() => {} }
    }
    #[cfg(windows)]
    {
        let _ = tokio::signal::ctrl_c().await;
    }
}

#[cfg(feature = "p2p")]
#[derive(Clone, Copy, clap::ValueEnum)]
enum ControlAction {
    /// Create the control journal. Until then the host accepts writes as before.
    Init,
    /// Refuse new writes and membership changes until released.
    Freeze,
    /// Accept writes again. Refused while an activation is pending.
    Release,
    /// Record the maintenance session: needs --coordinator and --nonce.
    Designate,
    /// On the designated coordinator, request the session: needs --inventory
    /// and --backup, and takes --profile. The serving host carries it out.
    Start,
    /// On the designated coordinator, request an abort of the proposal.
    Abort,
    Status,
}

#[derive(clap::Subcommand)]
enum Command {
    #[cfg(feature = "p2p")]
    ActivationInventory {
        #[command(subcommand)]
        command: syncstr_headless::activation_inventory::Command,
    },
    #[cfg(feature = "p2p")]
    SharedAudioInspect {
        #[arg(long)]
        data: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    SharedAudioActivate {
        #[arg(long)]
        data: std::path::PathBuf,
        #[arg(long)]
        expected_baseline: String,
    },
    /// Operate the activation control journal of a stopped host.
    #[cfg(feature = "p2p")]
    SharedAudioControl {
        #[arg(long)]
        data: std::path::PathBuf,
        #[arg(value_enum)]
        action: ControlAction,
        /// Host key of the session coordinator, for `designate`.
        #[arg(long)]
        coordinator: Option<String>,
        /// Session nonce as 64 hexadecimal digits, for `designate`.
        #[arg(long)]
        nonce: Option<String>,
        /// A projection profile the proposal requires, for `start`; repeatable.
        #[arg(long)]
        profile: Vec<String>,
        /// Inventory manifest digest as 64 hexadecimal digits, for `start`.
        #[arg(long)]
        inventory: Option<String>,
        /// Backup manifest digest as 64 hexadecimal digits, for `start`.
        #[arg(long)]
        backup: Option<String>,
    },
    #[cfg(feature = "p2p")]
    SharedAudioServe {
        #[arg(long)]
        data: std::path::PathBuf,
        #[arg(long)]
        identity: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long, default_value = "127.0.0.1:0")]
        peer_listen: Vec<std::net::SocketAddr>,
        #[arg(long)]
        peer_address_out: Option<std::path::PathBuf>,
        #[arg(
            long,
            value_name = "ID=ADDRESS_FILE",
            help = "Address file of another host, as its --peer-address-out wrote it; repeatable"
        )]
        peer_address: Vec<String>,
        #[arg(long, default_value = "127.0.0.1:8443")]
        listen: std::net::SocketAddr,
    },
    Init {
        #[arg(long, default_value = "identity")]
        identity: std::path::PathBuf,
        #[arg(long, default_value = "localhost")]
        host: String,
    },
    Serve {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long, default_value = "identity")]
        identity: std::path::PathBuf,
        #[arg(long, default_value = "127.0.0.1:8443")]
        listen: std::net::SocketAddr,
        /// Serve the token-free read API on a separate loopback HTTP socket.
        #[arg(long, requires = "api_address", value_parser = loopback_address)]
        api_listen: Option<std::net::SocketAddr>,
        /// HTTPS origin reported to devices in library information.
        #[arg(long, requires = "api_listen", value_parser = host_origin)]
        api_address: Option<String>,
        /// Serve the read-only library search for agents (MCP) on its own loopback HTTP socket.
        #[arg(long, value_parser = loopback_address)]
        mcp_listen: Option<std::net::SocketAddr>,
        #[cfg(feature = "p2p")]
        #[arg(long, requires = "peer_address_out")]
        peer_state: Option<std::path::PathBuf>,
        #[cfg(feature = "p2p")]
        #[arg(long, requires = "peer_state")]
        peer_address_out: Option<std::path::PathBuf>,
        #[cfg(feature = "p2p")]
        #[arg(long, value_enum, default_value = "direct")]
        peer_mode: syncstr_headless::peer::Mode,
        #[cfg(feature = "p2p")]
        #[arg(
            long,
            requires = "peer_state",
            help = "Fixed UDP listen address for P2P; repeat for IPv4 and IPv6"
        )]
        peer_listen: Vec<std::net::SocketAddr>,
        #[cfg(feature = "p2p")]
        #[arg(long, requires = "peer_state")]
        peer_directory: Option<String>,
        #[cfg(feature = "p2p")]
        #[arg(long, requires = "peer_directory")]
        peer_public_address: Option<std::net::SocketAddr>,
    },
    Catalog {
        #[command(flatten)]
        connection: crate::Connection,
    },
    Upload {
        #[command(flatten)]
        connection: crate::Connection,
        #[arg(long)]
        file: std::path::PathBuf,
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        artist: Option<String>,
        #[arg(long)]
        album: Option<String>,
    },
    Download {
        #[command(flatten)]
        connection: crate::Connection,
        #[arg(long)]
        id: String,
        #[arg(long)]
        output: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    PeerInit {
        #[arg(long)]
        state: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    ClusterInit {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    ClusterInvite {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        library_host: bool,
        #[arg(long, default_value = "600")]
        expires: u64,
        #[arg(long)]
        output: std::path::PathBuf,
        #[arg(long)]
        qr: bool,
    },
    #[cfg(feature = "p2p")]
    ClusterServe {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        relay_only: bool,
        #[arg(long)]
        peer_listen: Vec<std::net::SocketAddr>,
        #[arg(long)]
        peer_address_out: Option<std::path::PathBuf>,
        #[arg(long)]
        no_discovery: bool,
        #[arg(long, value_name = "ID=ADDRESS_FILE", requires = "no_discovery")]
        peer_address: Vec<String>,
    },
    #[cfg(feature = "p2p")]
    RelayServe {
        #[arg(long, default_value = "127.0.0.1:8080")]
        listen: std::net::SocketAddr,
        #[arg(long)]
        allowed_ids: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    RelayHealth {
        #[arg(long)]
        url: String,
    },
    #[cfg(feature = "p2p")]
    ClusterRelay {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long, required_unless_present = "disable", conflicts_with = "disable")]
        url: Option<String>,
        #[arg(long)]
        disable: bool,
    },
    #[cfg(feature = "p2p")]
    ClusterRelayIds {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    ClusterImport {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        entry: std::path::PathBuf,
        #[arg(long)]
        organization: Option<std::path::PathBuf>,
        #[arg(long)]
        file: std::path::PathBuf,
        #[arg(long)]
        restore: bool,
    },
    #[cfg(feature = "p2p")]
    ClusterDelete {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        object: String,
    },
    #[cfg(feature = "p2p")]
    ClusterResolve {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        object: String,
        #[arg(long)]
        selected: String,
    },
    #[cfg(feature = "p2p")]
    ClusterStatus {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    ClusterJoin {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        invitation: std::path::PathBuf,
        #[arg(long)]
        peer_listen: Vec<std::net::SocketAddr>,
        #[arg(long)]
        host_address: Option<std::path::PathBuf>,
    },
    #[cfg(feature = "p2p")]
    ClusterRevoke {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
        #[arg(long)]
        peer_state: std::path::PathBuf,
        #[arg(long)]
        member: String,
    },
    ClusterInfo {
        #[arg(long, default_value = "data")]
        data: std::path::PathBuf,
    },
    #[cfg(feature = "p2p")]
    PeerInfo {
        #[arg(long)]
        state: std::path::PathBuf,
        #[arg(long)]
        address: std::path::PathBuf,
        #[arg(long)]
        ip: Option<std::net::IpAddr>,
        #[arg(long)]
        qr: bool,
        #[arg(long, conflicts_with = "ip")]
        directory: Option<String>,
    },
    #[cfg(feature = "p2p")]
    PeerResolve {
        #[arg(long)]
        state: std::path::PathBuf,
        #[arg(long)]
        directory: String,
        #[arg(long)]
        peer: iroh::EndpointId,
    },
    #[cfg(feature = "p2p")]
    PeerPair {
        #[arg(long)]
        state: std::path::PathBuf,
        #[arg(long)]
        peer: iroh::EndpointId,
        #[arg(long)]
        revoke: bool,
    },
}

#[derive(clap::Args)]
struct Connection {
    #[arg(long, default_value = "https://localhost:8443")]
    url: String,
    #[arg(long, default_value = "identity/tls.crt")]
    cert: std::path::PathBuf,
    #[arg(long, default_value = "identity/token")]
    token_file: std::path::PathBuf,
}

impl crate::Connection {
    fn client(&self) -> anyhow::Result<syncstr_headless::client::Client> {
        syncstr_headless::client::Client::new(&self.url, &self.cert, &self.token_file)
    }
}

#[tokio::main]
async fn main() {
    use clap::Parser as _;
    if let Err(error) = crate::run(crate::Cli::parse()).await {
        eprintln!("{error:#}");
        std::process::exit(1);
    }
}

async fn run(cli: crate::Cli) -> anyhow::Result<()> {
    match cli.command {
        #[cfg(feature = "p2p")]
        crate::Command::ActivationInventory { command } => {
            syncstr_headless::activation_inventory::run(command)?;
        }
        #[cfg(feature = "p2p")]
        crate::Command::SharedAudioInspect { data } => {
            println!("{}", syncstr_headless::shared_audio::Store::inspect(&data)?);
        }
        #[cfg(feature = "p2p")]
        crate::Command::SharedAudioActivate {
            data,
            expected_baseline,
        } => {
            let store = syncstr_headless::shared_audio::Store::activate(&data, &expected_baseline)?;
            let catalog = store.catalog()?;
            println!("{}", serde_json::json!({"schema": store.generation()?, "baseline": catalog.baseline, "tracks": catalog.tracks.len()}));
        }
        #[cfg(feature = "p2p")]
        crate::Command::SharedAudioControl {
            data,
            action,
            coordinator,
            nonce,
            profile,
            inventory,
            backup,
        } => {
            let digest = |name: &str, value: Option<String>| -> anyhow::Result<[u8; 32]> {
                let value = value.ok_or_else(|| anyhow::anyhow!("start needs --{name}"))?;
                hex::decode(value)?
                    .try_into()
                    .map_err(|_| anyhow::anyhow!("--{name} must be 64 hexadecimal digits"))
            };
            let host_text = |key: &[u8; 32]| -> anyhow::Result<String> {
                Ok(iroh::EndpointId::from_bytes(key)?.to_string())
            };
            let store = syncstr_headless::shared_audio::Store::open(&data)?;
            match action {
                crate::ControlAction::Init => store.control_initialize()?,
                crate::ControlAction::Freeze => store.control_freeze()?,
                crate::ControlAction::Release => store.control_release()?,
                crate::ControlAction::Designate => {
                    let key = coordinator
                        .ok_or_else(|| anyhow::anyhow!("designate needs --coordinator"))?
                        .parse::<iroh::EndpointId>()?;
                    let nonce = nonce.ok_or_else(|| anyhow::anyhow!("designate needs --nonce"))?;
                    let nonce: [u8; 32] = hex::decode(nonce)?
                        .try_into()
                        .map_err(|_| anyhow::anyhow!("--nonce must be 64 hexadecimal digits"))?;
                    let coordinator = store.control_host(*key.as_bytes())?;
                    store.control_designate(&syncstr_headless::activation_control::Session {
                        coordinator,
                        nonce,
                    })?;
                }
                crate::ControlAction::Start => store.control_start(
                    &profile.into_iter().collect(),
                    digest("inventory", inventory)?,
                    digest("backup", backup)?,
                )?,
                crate::ControlAction::Abort => store.control_request_abort()?,
                crate::ControlAction::Status => {}
            }
            let state = match store.control_inspect() {
                Ok(state) => state,
                // Freezing succeeds on a journal that cannot be inspected.
                Err(error) if matches!(action, crate::ControlAction::Freeze) => {
                    println!("{}", serde_json::json!({"frozen": true, "review_required": error.to_string()}));
                    return Ok(());
                }
                Err(error) => return Err(error),
            };
            println!(
                "{}",
                serde_json::json!({
                    "epoch": state.epoch,
                    "head": state.head.map(hex::encode),
                    "minimum_profiles": state.minimum_profiles,
                    "frozen": state.frozen,
                    "released": state.released,
                    "halted": state.halted,
                    "pending_preparations": state.pending_preparations.iter().map(hex::encode).collect::<Vec<_>>(),
                    "pending_certificates": state.pending_certificates.iter().map(hex::encode).collect::<Vec<_>>(),
                    "all_installations_recorded": state.all_installations_recorded,
                    "unacknowledged_hosts": state.unacknowledged.iter().map(host_text).collect::<anyhow::Result<Vec<_>>>()?,
                    "aborted": state.aborted.iter().map(hex::encode).collect::<Vec<_>>(),
                    "withdrawn": state.withdrawn.iter().map(hex::encode).collect::<Vec<_>>(),
                    "session": match store.control_session()? {
                        Some(session) => serde_json::json!({
                            "coordinator": host_text(&session.coordinator.key)?,
                            "nonce": hex::encode(session.nonce),
                        }),
                        None => serde_json::Value::Null,
                    },
                    "request": match store.control_request()? {
                        Some(request) => serde_json::json!({
                            "profiles": request.profiles,
                            "inventory": hex::encode(request.inventory),
                            "backup": hex::encode(request.backup),
                            "proposal": request.proposal.map(hex::encode),
                            "abort": request.abort,
                        }),
                        None => serde_json::Value::Null,
                    },
                })
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::SharedAudioServe {
            data,
            identity,
            peer_state,
            peer_listen,
            peer_address_out,
            peer_address,
            listen,
        } => {
            anyhow::ensure!(peer_address.len() <= 256, "too many given peer addresses");
            let given = peer_address
                .iter()
                .map(|value| {
                    let (id, path) = value
                        .split_once('=')
                        .ok_or_else(|| anyhow::anyhow!("expected ID=ADDRESS_FILE"))?;
                    syncstr_headless::shared_audio_net::address(std::path::Path::new(path), id.parse()?)
                })
                .collect::<anyhow::Result<Vec<_>>>()?;
            let store = syncstr_headless::shared_audio::Store::open(&data)?;
            store.control_guard(
                &syncstr_headless::activation_control::PROFILES
                    .iter()
                    .map(|profile| (*profile).to_owned())
                    .collect(),
            )?;
            let signer = std::sync::Arc::new(syncstr_headless::peer::Identity::open(&peer_state)?);
            let (endpoint, _endpoint_lock) = signer.cluster_endpoint(&peer_listen).await?;
            if let Some(path) = peer_address_out {
                std::fs::write(path, serde_json::to_vec_pretty(&endpoint.addr())?)?;
            }
            let discovery = syncstr_headless::cluster_discovery::Discovery::start(&endpoint)?;
            let (discovered, discoveries) = tokio::sync::mpsc::channel(256);
            let mut cluster_tasks = tokio::task::JoinSet::new();
            cluster_tasks.spawn(syncstr_headless::shared_audio_net::serve(
                endpoint.clone(),
                store.clone(),
                signer.clone(),
            ));
            cluster_tasks.spawn(async move {
                while let Ok(address) = discovery.next().await {
                    discovered.send(address).await?;
                }
                anyhow::Ok(())
            });
            cluster_tasks.spawn(syncstr_headless::shared_audio_net::synchronize(
                endpoint.clone(), store.clone(), signer.clone(), discoveries, given,
            ));
            let token = syncstr_headless::identity::token(&identity.join("token"))?;
            let tls = syncstr_headless::identity::tls(&identity).await?;
            let listener = std::net::TcpListener::bind(listen)?;
            listener.set_nonblocking(true)?;
            let handle = axum_server::Handle::new();
            let shutdown = handle.clone();
            tokio::spawn(async move {
                wait_for_shutdown().await;
                shutdown.graceful_shutdown(Some(std::time::Duration::from_secs(30)));
            });
            let server = axum_server::from_tcp_rustls(listener, tls)?
                .handle(handle)
                .serve(syncstr_headless::shared_audio_api::router(store, signer, &token).into_make_service());
            tokio::select! {
                result = server => result?,
                result = cluster_tasks.join_next() => {
                    result.ok_or_else(|| anyhow::anyhow!("shared cluster service stopped"))???;
                }
            }
            cluster_tasks.abort_all();
            endpoint.close().await;
        }
        crate::Command::Init { identity, host } => {
            syncstr_headless::identity::initialize(&identity, &host)?;
            println!(
                "Created tls.crt, tls.key, and token in {}",
                identity.display()
            );
        }
        crate::Command::Serve {
            data,
            identity,
            listen,
            api_listen,
            api_address,
            mcp_listen,
            #[cfg(feature = "p2p")]
            peer_state,
            #[cfg(feature = "p2p")]
            peer_address_out,
            #[cfg(feature = "p2p")]
            peer_mode,
            #[cfg(feature = "p2p")]
            peer_listen,
            #[cfg(feature = "p2p")]
            peer_directory,
            #[cfg(feature = "p2p")]
            peer_public_address,
        } => {
            let token = syncstr_headless::identity::token(&identity.join("token"))?;
            let tls = syncstr_headless::identity::tls(&identity).await?;
            let store = syncstr_headless::store::Store::open(&data)?;
            #[cfg(feature = "p2p")]
            let peer = if let Some(state) = peer_state {
                let identity = std::sync::Arc::new(syncstr_headless::peer::Identity::open(&state)?);
                if state.join("peers").is_dir() {
                    let known = store.cluster_inventory().await?.peers;
                    for peer in identity.allowed_peers()? {
                        if known.iter().any(|saved| saved.id == peer.to_string()) {
                            continue;
                        }
                        store
                            .remember_cluster_peer(syncstr_headless::cluster::KnownPeer {
                                id: peer.to_string(),
                                name: "Legacy peer".into(),
                                address: None,
                            })
                            .await?;
                    }
                }
                let (endpoint, lock) = identity.endpoint(peer_mode, &peer_listen).await?;
                let publisher = if let Some(directory) = peer_directory {
                    anyhow::ensure!(
                        peer_mode == syncstr_headless::peer::Mode::Direct,
                        "Directory currently supports direct-only nodes"
                    );
                    let origin = syncstr_headless::rendezvous::service(&directory)?;
                    if syncstr_headless::rendezvous::publish(
                        &identity,
                        &endpoint,
                        &origin,
                        &peer_listen,
                        peer_public_address,
                    )
                    .await
                    .is_err()
                    {
                        eprintln!("Directory announcement failed; direct P2P remains available");
                    }
                    let identity = identity.clone();
                    let endpoint = endpoint.clone();
                    Some(tokio::spawn(async move {
                        let mut interval =
                            tokio::time::interval(std::time::Duration::from_secs(60));
                        interval.tick().await;
                        loop {
                            interval.tick().await;
                            if syncstr_headless::rendezvous::publish(
                                &identity,
                                &endpoint,
                                &origin,
                                &peer_listen,
                                peer_public_address,
                            )
                            .await
                            .is_err()
                            {
                                eprintln!(
                                    "Directory announcement failed; direct P2P remains available"
                                );
                            }
                        }
                    }))
                } else {
                    None
                };
                syncstr_headless::peer::Address::write(&endpoint, &peer_address_out.unwrap())?;
                let task = tokio::spawn(syncstr_headless::peer::serve(
                    identity,
                    endpoint.clone(),
                    store.clone(),
                ));
                Some((endpoint, lock, task, publisher))
            } else {
                None
            };
            let listener = std::net::TcpListener::bind(listen)?;
            listener.set_nonblocking(true)?;
            let api_listener = api_listen.map(std::net::TcpListener::bind).transpose()?;
            let mcp_listener = mcp_listen.map(std::net::TcpListener::bind).transpose()?;
            let handle = axum_server::Handle::new();
            let shutdown = handle.clone();
            let api_handle = axum_server::Handle::new();
            let api_shutdown = api_handle.clone();
            let mcp_handle = axum_server::Handle::new();
            let mcp_shutdown = mcp_handle.clone();
            tokio::spawn(async move {
                wait_for_shutdown().await;
                let grace = Some(std::time::Duration::from_secs(30));
                shutdown.graceful_shutdown(grace);
                api_shutdown.graceful_shutdown(grace);
                mcp_shutdown.graceful_shutdown(grace);
            });
            let mcp_store = store.clone();
            let mcp = async move {
                let Some(listener) = mcp_listener else {
                    return Ok(());
                };
                println!("Agent library search listening on http://{}/mcp", listener.local_addr()?);
                syncstr_headless::host_api::listener(listener)?
                    .handle(mcp_handle)
                    .serve(syncstr_headless::host_api::mcp_router(mcp_store).into_make_service())
                    .await
            };
            println!("Listening on https://{}", listener.local_addr()?);
            let mut server = axum_server::from_tcp_rustls(listener, tls)?.handle(handle);
            configure_http(server.http_builder());
            let legacy = server
                .serve(syncstr_headless::api::router(store.clone(), &token).into_make_service());
            if let Some(listener) = api_listener {
                println!("Host API listening on http://{}", listener.local_addr()?);
                let api = syncstr_headless::host_api::listener(listener)?.handle(api_handle);
                let router = syncstr_headless::host_api::router(
                    store,
                    api_address.expect("required by --api-listen"),
                );
                tokio::try_join!(legacy, api.serve(router.into_make_service()), mcp)?;
            } else {
                tokio::try_join!(legacy, mcp)?;
            }
            #[cfg(feature = "p2p")]
            if let Some((endpoint, _lock, task, publisher)) = peer {
                if let Some(publisher) = publisher {
                    publisher.abort();
                }
                endpoint.close().await;
                task.await?;
            }
        }
        crate::Command::Catalog { connection } => {
            println!(
                "{}",
                serde_json::to_string(&connection.client()?.catalog().await?)?
            );
        }
        crate::Command::Upload {
            connection,
            file,
            title,
            artist,
            album,
        } => {
            println!(
                "{}",
                serde_json::to_string(
                    &connection
                        .client()?
                        .upload(&file, title, artist, album)
                        .await?
                )?
            );
        }
        crate::Command::Download {
            connection,
            id,
            output,
        } => {
            connection.client()?.download(&id, &output).await?;
        }
        #[cfg(feature = "p2p")]
        crate::Command::PeerInit { state } => {
            println!("{}", syncstr_headless::peer::Identity::initialize(&state)?);
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterInit { data, peer_state } => {
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            println!(
                "{}",
                serde_json::to_string(&store.create_cluster(identity.id().to_string()).await?)?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterInvite {
            data,
            peer_state,
            library_host,
            expires,
            output,
            qr,
        } => {
            use std::io::Write as _;
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            let invite = store
                .create_cluster_invitation(
                    &identity,
                    library_host,
                    syncstr_headless::rendezvous::now()? / 1000,
                    expires,
                )
                .await?;
            let mut options = syncstr_headless::platform_fs::private_file_options();
            let mut file = options.write(true).create_new(true).open(&output)?;
            file.write_all(&serde_json::to_vec(&invite)?)?;
            file.sync_all()?;
            syncstr_headless::platform_fs::sync_directory(
                output
                    .parent()
                    .filter(|parent| !parent.as_os_str().is_empty())
                    .unwrap_or(std::path::Path::new(".")),
            )?;
            println!("Invitation written to {}", output.display());
            if qr {
                let code = qrcode::QrCode::new(serde_json::to_vec(&invite)?)?;
                println!(
                    "{}",
                    code.render::<qrcode::render::unicode::Dense1x2>()
                        .dark_color(qrcode::render::unicode::Dense1x2::Light)
                        .light_color(qrcode::render::unicode::Dense1x2::Dark)
                        .build()
                );
            }
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterRelay {
            data,
            url,
            disable: _,
        } => {
            let store = syncstr_headless::store::Store::open(&data)?;
            store.set_cluster_relay(url).await?;
            println!(
                "{}",
                serde_json::to_string(&serde_json::json!({"relay": store.cluster_relay().await?}))?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterRelayIds { data } => {
            let store = syncstr_headless::store::Store::open(&data)?;
            let proof = store.cluster_membership_proof().await?;
            let members: std::collections::BTreeSet<_> = proof
                .grants
                .iter()
                .filter(|grant| proof.verify(&grant.id).is_ok())
                .map(|grant| &grant.member)
                .collect();
            println!("{}", serde_json::to_string(&members)?);
        }
        #[cfg(feature = "p2p")]
        crate::Command::RelayServe {
            listen,
            allowed_ids,
        } => {
            syncstr_headless::relay::run(listen, allowed_ids).await?;
        }
        #[cfg(feature = "p2p")]
        crate::Command::RelayHealth { url } => {
            println!(
                "{}",
                serde_json::to_string(&syncstr_headless::relay::health(&url).await?)?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterServe {
            data,
            peer_state,
            relay_only,
            peer_listen,
            peer_address_out,
            no_discovery,
            peer_address,
        } => {
            let identity =
                std::sync::Arc::new(syncstr_headless::peer::Identity::open(&peer_state)?);
            let store = syncstr_headless::store::Store::open(&data)?;
            let relay = store.cluster_relay().await?;
            anyhow::ensure!(peer_address.len() <= 256, "too many explicit peers");
            let peers = peer_address
                .iter()
                .map(|value| {
                    let (id, path) = value
                        .split_once('=')
                        .ok_or_else(|| anyhow::anyhow!("expected ID=ADDRESS_FILE"))?;
                    syncstr_headless::peer::Address::read(std::path::Path::new(path), id.parse()?)?
                        .endpoint()
                })
                .collect::<anyhow::Result<Vec<_>>>()?;
            let (endpoint, _lock) = identity
                .cluster_remote_endpoint(&peer_listen, relay.as_deref(), relay_only)
                .await?;
            // This service handles legacy protocols; v5 is served by shared-audio-serve.
            endpoint.set_alpns(vec![
                syncstr_headless::cluster_net::ENROLLMENT_ALPN.to_vec(),
                syncstr_headless::cluster_sync::ALPN.to_vec(),
                syncstr_headless::playlist_sync::ALPN.to_vec(),
            ]);
            let discovery = if no_discovery {
                None
            } else {
                Some(syncstr_headless::cluster_discovery::Discovery::start(
                    &endpoint,
                )?)
            };
            println!("Cluster LAN endpoint {}", identity.id());
            let task = tokio::spawn(syncstr_headless::cluster_net::serve(
                identity.clone(),
                endpoint.clone(),
                store.clone(),
            ));
            let mut replication = tokio::spawn(syncstr_headless::cluster_sync::run_lan(
                identity,
                endpoint.clone(),
                store,
                discovery,
                peers,
            ));
            if let Some(path) = peer_address_out {
                syncstr_headless::peer::Address::write(&endpoint, &path)?;
            }
            tokio::select! { _ = wait_for_shutdown() => {}, result = &mut replication => { result??; } }
            replication.abort();
            endpoint.close().await;
            task.await?;
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterImport {
            data,
            peer_state,
            entry,
            organization,
            file,
            restore,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            let entry = serde_json::from_slice(&std::fs::read(entry)?)?;
            let organization = organization
                .map(std::fs::read)
                .transpose()?
                .map(|bytes| serde_json::from_slice(&bytes))
                .transpose()?;
            store
                .import_cluster_file(&identity, entry, organization, &file, restore)
                .await?;
            println!("Audio verified and stored");
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterDelete {
            data,
            peer_state,
            object,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            let record = store
                .publish_cluster_change(
                    &identity,
                    object,
                    syncstr_headless::cluster_changes::Action::Delete,
                )
                .await?;
            store
                .project_cluster_metadata(record.object.clone())
                .await?;
            println!("{}", serde_json::to_string_pretty(&record)?);
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterResolve {
            data,
            peer_state,
            object,
            selected,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            let record = store
                .publish_cluster_change(
                    &identity,
                    object,
                    syncstr_headless::cluster_changes::Action::Resolve { selected },
                )
                .await?;
            println!("{}", serde_json::to_string_pretty(&record)?);
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterStatus { data } => {
            let store = syncstr_headless::store::Store::open(&data)?;
            println!(
                "{}",
                serde_json::to_string_pretty(
                    &serde_json::json!({ "objects": store.cluster_object_states().await?, "receipts": store.cluster_receipts().await?, "jobs": store.cluster_jobs().await?, "membershipConflicts": store.cluster_membership_proof().await?.membership_conflicts()? })
                )?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterJoin {
            data,
            peer_state,
            invitation,
            peer_listen,
            host_address,
        } => {
            use std::io::Read as _;
            let mut bytes = Vec::new();
            std::fs::File::open(invitation)?
                .take(16385)
                .read_to_end(&mut bytes)?;
            anyhow::ensure!(bytes.len() <= 16384, "invitation too large");
            let invite: syncstr_headless::enrollment::Invitation = serde_json::from_slice(&bytes)?;
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            let (endpoint, _lock) = identity.cluster_endpoint(&peer_listen).await?;
            if let Some(path) = host_address {
                let address = syncstr_headless::peer::Address::read(&path, invite.host.parse()?)?
                    .endpoint()?;
                let result = syncstr_headless::cluster_net::enroll(
                    &identity, &endpoint, address, &invite, &store,
                )
                .await;
                endpoint.close().await;
                result?;
                println!("Joined cluster {}", invite.cluster);
                return Ok(());
            }
            let discovery = syncstr_headless::cluster_discovery::Discovery::start(&endpoint)?;
            let mut candidates = 0;
            let mut phase = "waiting for the pinned host via mDNS";
            let result = tokio::time::timeout(std::time::Duration::from_secs(30), async {
                loop {
                    let address = discovery.next().await?;
                    candidates += 1;
                    if address.id.to_string() != invite.host {
                        continue;
                    }
                    phase = "enrolling with the discovered pinned host";
                    break syncstr_headless::cluster_net::enroll(
                        &identity, &endpoint, address, &invite, &store,
                    )
                    .await;
                }
            })
            .await;
            endpoint.close().await;
            result.map_err(|_| anyhow::anyhow!(
                "LAN enrollment timed out after 30 seconds: {phase}; resolved candidates: {candidates}"
            ))??;
            println!("Joined cluster {}", invite.cluster);
        }
        #[cfg(feature = "p2p")]
        crate::Command::ClusterRevoke {
            data,
            peer_state,
            member,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&peer_state)?;
            let store = syncstr_headless::store::Store::open(&data)?;
            println!(
                "{}",
                serde_json::to_string(&store.revoke_cluster_member(&identity, member).await?)?
            );
        }
        crate::Command::ClusterInfo { data } => {
            let store = syncstr_headless::store::Store::open(&data)?;
            println!(
                "{}",
                serde_json::to_string(&store.cluster_inventory().await?)?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::PeerInfo {
            state,
            address,
            ip,
            qr,
            directory,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&state)?;
            let mut address = syncstr_headless::peer::Address::read(&address, identity.id())?;
            if let Some(directory) = directory {
                address.directory =
                    Some(syncstr_headless::rendezvous::service(&directory)?.to_string());
                address.addresses.clear();
                address.relay = None;
            }
            if let Some(ip) = ip {
                address.addresses.retain(|value| value.ip() == ip);
                anyhow::ensure!(
                    !address.addresses.is_empty(),
                    "IP is not in the node's address record"
                );
            }
            anyhow::ensure!(
                address.addresses.len() <= 32,
                "too many addresses; select a reachable IP with --ip"
            );
            anyhow::ensure!(
                !address.addresses.is_empty()
                    || address.relay.is_some()
                    || address.directory.is_some(),
                "no reachable address"
            );
            let text = serde_json::to_string(&address)?;
            if qr {
                let code = qrcode::QrCode::new(text.as_bytes())?;
                println!(
                    "{}",
                    code.render::<qrcode::render::unicode::Dense1x2>()
                        .dark_color(qrcode::render::unicode::Dense1x2::Light)
                        .light_color(qrcode::render::unicode::Dense1x2::Dark)
                        .build()
                );
            }
            println!("{text}");
        }
        #[cfg(feature = "p2p")]
        crate::Command::PeerResolve {
            state,
            directory,
            peer,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&state)?;
            let origin = syncstr_headless::rendezvous::service(&directory)?;
            println!(
                "{}",
                serde_json::to_string(
                    &syncstr_headless::rendezvous::resolve(&identity, &origin, peer).await?
                )?
            );
        }
        #[cfg(feature = "p2p")]
        crate::Command::PeerPair {
            state,
            peer,
            revoke,
        } => {
            let identity = syncstr_headless::peer::Identity::open(&state)?;
            if revoke {
                identity.unpair(peer)?;
            } else {
                identity.pair(peer)?;
            }
        }
    }
    Ok(())
}

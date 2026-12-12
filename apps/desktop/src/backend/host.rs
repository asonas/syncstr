use crate::backend::catalog::{Catalog, Entry};
use std::time::Duration;

#[derive(Clone, serde::Deserialize)]
pub struct Info {
    pub library: String,
    pub name: String,
}

pub fn origin(input: &str) -> anyhow::Result<String> {
    let invalid = "Enter an HTTPS host address without a path, credentials or query.";
    let text = input.trim();
    let (scheme, authority) = text
        .split_once("://")
        .ok_or_else(|| anyhow::anyhow!(invalid))?;
    let authority = authority.strip_suffix('/').unwrap_or(authority);
    anyhow::ensure!(
        scheme.eq_ignore_ascii_case("https")
            && !authority.is_empty()
            && !authority.contains(['/', '\\', '?', '#', '@', '%'])
            && !authority.ends_with(':')
            && !authority
                .chars()
                .any(|ch| ch.is_whitespace() || ch.is_control()),
        invalid
    );
    let url = reqwest::Url::parse(text).map_err(|_| anyhow::anyhow!(invalid))?;
    anyhow::ensure!(url.host().is_some() && url.port() != Some(0), invalid);
    Ok(url.origin().ascii_serialization())
}

pub fn client() -> reqwest::ClientBuilder {
    let _ = rustls::crypto::ring::default_provider().install_default();
    reqwest::Client::builder()
        .https_only(true)
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(60))
}

async fn body_bytes(mut response: reqwest::Response, limit: usize) -> anyhow::Result<Vec<u8>> {
    anyhow::ensure!(
        response.status() == 200,
        "Host returned HTTP {}",
        response.status()
    );
    let mut body = Vec::new();
    while let Some(bytes) = response.chunk().await? {
        anyhow::ensure!(
            body.len() + bytes.len() <= limit,
            "Host response is too large"
        );
        body.extend_from_slice(&bytes);
    }
    Ok(body)
}

pub async fn inspect(client: &reqwest::Client, address: &str) -> anyhow::Result<Info> {
    let response = client
        .get(format!("{address}/api/v1/library"))
        .timeout(Duration::from_secs(15))
        .send()
        .await?;
    let info: Info = serde_json::from_slice(&body_bytes(response, 1024 * 1024).await?)?;
    anyhow::ensure!(
        !info.library.is_empty() && !info.name.trim().is_empty(),
        "Missing library information"
    );
    Ok(info)
}

pub async fn catalog(
    client: &reqwest::Client,
    address: &str,
    id: &str,
    cached: Option<&Catalog>,
) -> anyhow::Result<Option<Catalog>> {
    let mut request = client
        .get(format!("{address}/api/v1/catalog"))
        .timeout(Duration::from_secs(15));
    if let Some(old) = cached {
        request = request.header(reqwest::header::IF_NONE_MATCH, old.etag());
    }
    let response = request.send().await?;
    let tag = response.headers().get(reqwest::header::ETAG).cloned();
    if response.status() == 304 {
        anyhow::ensure!(
            cached.is_some_and(|old| tag.as_ref().is_some_and(|tag| tag == &old.etag())),
            "Unexpected catalog response"
        );
        return Ok(None);
    }
    let catalog: Catalog = serde_json::from_slice(&body_bytes(response, 256 * 1024 * 1024).await?)?;
    anyhow::ensure!(
        catalog.id == id,
        "The host library changed. Check the host again."
    );
    anyhow::ensure!(
        tag.is_some_and(|tag| tag == catalog.etag()),
        "Catalog identifier mismatch"
    );
    Ok(Some(catalog))
}

pub async fn audio(
    client: &reqwest::Client,
    address: &str,
    entry: &Entry,
    path: &std::path::Path,
) -> anyhow::Result<()> {
    use sha2::Digest as _;
    use std::io::Write as _;
    let hash = &entry.sha256;
    let mut response = client
        .get(format!("{address}/api/v1/audio/{hash}"))
        .send()
        .await?;
    anyhow::ensure!(
        response.status() == 200,
        "Audio request returned HTTP {}",
        response.status()
    );
    anyhow::ensure!(
        response.content_length() == Some(entry.track.size),
        "Audio size mismatch"
    );
    let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
    let mut digest = sha2::Sha256::new();
    let mut size = 0;
    while let Some(chunk) = response.chunk().await? {
        size += chunk.len() as u64;
        anyhow::ensure!(size <= entry.track.size, "Audio too large");
        digest.update(&chunk);
        file.write_all(&chunk)?;
    }
    anyhow::ensure!(
        size == entry.track.size && format!("{:x}", digest.finalize()) == *hash,
        "Audio verification failed"
    );
    file.as_file().sync_all()?;
    file.persist(path)?;
    Ok(())
}
pub async fn artwork(
    client: &reqwest::Client,
    origin: &str,
    root: &std::path::Path,
    hash: &str,
) -> anyhow::Result<std::path::PathBuf> {
    use sha2::Digest as _;
    use std::io::Write as _;
    anyhow::ensure!(super::catalog::valid_hash(hash), "Invalid artwork ID");
    let dir = root.join("artwork");
    std::fs::create_dir_all(&dir)?;
    let path = dir.join(format!("{hash}.jpg"));
    if path.is_file()
        && path.metadata()?.len() <= 512 * 1024
        && format!("{:x}", sha2::Sha256::digest(std::fs::read(&path)?)) == hash
    {
        return Ok(path);
    }
    let response = client
        .get(format!("{origin}/api/v1/artwork/{hash}"))
        .timeout(Duration::from_secs(15))
        .send()
        .await?;
    let data = body_bytes(response, 512 * 1024).await?;
    anyhow::ensure!(
        format!("{:x}", sha2::Sha256::digest(&data)) == hash && data.starts_with(&[0xff, 0xd8]),
        "Artwork verification failed"
    );
    let mut temp = tempfile::NamedTempFile::new_in(&dir)?;
    temp.write_all(&data)?;
    temp.persist(&path)?;
    Ok(path)
}

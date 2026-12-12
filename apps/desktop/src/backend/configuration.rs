#[derive(Clone)]
pub struct Config {
    pub root: std::path::PathBuf,
    pub host: Option<String>,
    pub muted: bool,
}
impl Config {
    pub fn arguments() -> anyhow::Result<Self> {
        let mut config = Self {
            root: std::path::PathBuf::from(
                std::env::var_os("LOCALAPPDATA")
                    .ok_or_else(|| anyhow::anyhow!("LOCALAPPDATA is unavailable"))?,
            )
            .join("SyncstrDesktop"),
            host: None,
            muted: false,
        };
        let mut arguments = std::env::args().skip(1);
        while let Some(argument) = arguments.next() {
            match argument.as_str() {
                "--profile" => {
                    config.root = arguments
                        .next()
                        .ok_or_else(|| anyhow::anyhow!("--profile needs a directory"))?
                        .into()
                }
                "--host" => {
                    config.host = Some(
                        arguments
                            .next()
                            .ok_or_else(|| anyhow::anyhow!("--host needs an HTTPS address"))?,
                    );
                }
                "--muted" => config.muted = true,
                "--demo" => {}
                _ => anyhow::bail!("Unknown option: {argument}"),
            }
        }
        if !config.root.is_absolute() {
            config.root = std::env::current_dir()?.join(config.root);
        }
        Ok(config)
    }
}

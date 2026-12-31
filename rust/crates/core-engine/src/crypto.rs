use std::fs;
use std::path::Path;
use std::sync::{Arc, OnceLock};

use anyhow::{Context, Result};
use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair, PKCS_ECDSA_P256_SHA256};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, ServerConfig, SignatureScheme};
use sha2::{Digest, Sha256};

use core_protocol::brand::APP_SLUG;

static CRYPTO_INIT: OnceLock<()> = OnceLock::new();

#[allow(deprecated)]
fn ring_provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

pub fn ensure_crypto_provider() {
    CRYPTO_INIT.get_or_init(|| {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

#[derive(Clone)]
pub struct DeviceTlsIdentity {
    pub cert_der: Vec<u8>,
    pub key_der: Vec<u8>,
    pub fingerprint_sha256: String,
    pub server_config: Arc<ServerConfig>,
}

impl DeviceTlsIdentity {
    /// Load existing device TLS keypair/cert from `data_dir` or generate a fresh ECDSA P-256 identity.
    pub fn load_or_create(data_dir: &Path, device_id: &str) -> Result<Self> {
        ensure_crypto_provider();
        fs::create_dir_all(data_dir).context("create identity data_dir")?;

        let cert_path = data_dir.join("identity.der");
        let key_path = data_dir.join("identity.key.der");

        let (cert_der, key_der) = if cert_path.exists() && key_path.exists() {
            (
                fs::read(&cert_path).context("read identity.der")?,
                fs::read(&key_path).context("read identity.key.der")?,
            )
        } else {
            let key_pair = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)
                .context("generate ECDSA P-256 identity key")?;
            let mut params = CertificateParams::new(vec![
                format!("{APP_SLUG}.local"),
                "localhost".to_string(),
                "127.0.0.1".to_string(),
            ])?;
            let mut dn = DistinguishedName::new();
            dn.push(DnType::CommonName, format!("{APP_SLUG}-{device_id}"));
            params.distinguished_name = dn;
            let cert = params.self_signed(&key_pair)?;
            let cert_bytes = cert.der().to_vec();
            let key_bytes = key_pair.serialize_der();

            fs::write(&cert_path, &cert_bytes).context("write identity.der")?;
            fs::write(&key_path, &key_bytes).context("write identity.key.der")?;
            (cert_bytes, key_bytes)
        };

        let fingerprint_sha256 = sha256_hex(&cert_der);

        let cert_chain = vec![CertificateDer::from(cert_der.clone())];
        let priv_key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_der.clone()));

        let mut server_cfg = ServerConfig::builder_with_provider(ring_provider())
            .with_safe_default_protocol_versions()
            .context("tls protocol versions")?
            .with_no_client_auth()
            .with_single_cert(cert_chain, priv_key)
            .context("build rustls ServerConfig")?;
        // Force HTTP/1.1 ALPN so bulk file bodies use kernel TCP scaling without h2 window caps.
        server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];

        Ok(Self {
            cert_der,
            key_der,
            fingerprint_sha256,
            server_config: Arc::new(server_cfg),
        })
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    let digest = hasher.finalize();
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

/// Build a rustls ClientConfig with optional strict SHA-256 certificate fingerprint pinning
/// (used for QR pairing & TOFU-known peers) or fingerprint capture for first-time mDNS peers.
pub fn build_peer_client_config(expected_fingerprint_sha256: Option<String>) -> Arc<ClientConfig> {
    ensure_crypto_provider();
    let verifier = Arc::new(PeerCertVerifier {
        expected_fingerprint: expected_fingerprint_sha256.map(|s| s.to_ascii_lowercase()),
    });
    let mut cfg = ClientConfig::builder_with_provider(ring_provider())
        .with_safe_default_protocol_versions()
        .expect("safe default TLS versions")
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();
    cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    Arc::new(cfg)
}

#[derive(Debug)]
struct PeerCertVerifier {
    expected_fingerprint: Option<String>,
}

impl ServerCertVerifier for PeerCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, TlsError> {
        let actual_fp = sha256_hex(end_entity.as_ref());
        if let Some(expected) = &self.expected_fingerprint {
            if actual_fp != *expected {
                return Err(TlsError::General(format!(
                    "peer certificate fingerprint mismatch: expected {expected}, got {actual_fp}"
                )));
            }
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &ring_provider().signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &ring_provider().signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        ring_provider()
            .signature_verification_algorithms
            .supported_schemes()
    }
}

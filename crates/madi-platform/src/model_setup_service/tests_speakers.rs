use super::*;

async fn enable(service: &ModelSetupService, url: String) {
    let mut inner = service.inner.lock().await;
    inner.speakers = Some(DownloadState::Idle);
    inner.downloader = Some(Downloader::fixture_client());
    let unused = "http://127.0.0.1:9/unused".to_string();
    inner.fixtures = Some([
        fixture(TRANSCRIPTION, unused.clone()),
        fixture(inner.state.variant.asset(), unused),
        fixture(SPEAKERS, url),
    ]);
}

#[tokio::test]
async fn an_existing_install_gets_the_speaker_model_without_leaving_the_app() {
    let root = tempfile::tempdir().unwrap();
    let (service, _) = service(root.path(), false);
    let (url, release, server) = server(b"abc", false);
    enable(&service, url).await;
    // A first run downloads nothing before the user chooses.
    service.fetch_speakers().await;
    assert_eq!(service.snapshot().await.speakers, Some(DownloadState::Idle));

    service.inner.lock().await.state.required = DownloadState::Ready;
    service.fetch_speakers().await;
    let _ = release.send(());
    let done = until(&service, |s| s.speakers == Some(DownloadState::Ready)).await;
    assert!(done.can_enter_app);
    assert!(root.path().join("Madi").join(SPEAKERS.name).exists());
    server.join().unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn a_failed_speaker_download_never_blocks_the_app_and_counts_as_missing() {
    let root = tempfile::tempdir().unwrap();
    let (service, _) = service(root.path(), false);
    enable(&service, "http://127.0.0.1:9/refused".into()).await;
    service.inner.lock().await.state.required = DownloadState::Ready;
    service.fetch_speakers().await;
    let failed = until(&service, |s| {
        matches!(s.speakers, Some(DownloadState::Failed(_)))
    })
    .await;
    assert!(failed.can_enter_app);
    assert!(!failed.has_retryable_download);
    assert_eq!(
        failed.transcription_download_size,
        SPEAKERS.size_bytes.to_string()
    );
    assert_eq!(
        failed.required_size,
        (TRANSCRIPTION.size_bytes + SPEAKERS.size_bytes).to_string()
    );
    // Shutdown reports the failure it joined; the download is over either way.
    assert!(service.shutdown().await.is_err());
}

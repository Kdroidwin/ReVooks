# ReVooks privacy notes

ReVooks keeps the library, linked-file locations, reading position, tags, bookmarks, and reader settings on the device by default. The app does not include an advertising, analytics, or crash-reporting SDK.

Some features contact the service needed for the action you choose. Examples include browsing or downloading from Aozora Bunko and Tadoku, browsing public novel sites, downloading dictionaries or optional models, requesting word audio, and connecting to an OCR or book server. Those services receive the network request and the information needed to fulfill it, and may process it under their own privacy policies. ReVooks does not send routine reading history to a ReVooks-operated account service.

If you configure a Komga, Kavita, OCR, translation, or other server, that server receives the data required by the feature you use. In particular, progress synchronization sends reading progress to the server you configured. Backups are created only when you start an export or enable a backup option and are saved to the destination you select.

On Android, the file browser uses storage access to read files and folders on the device. Linked books remain at their original paths; importing a book copies or converts data into the app's library as described by the import flow.

This note describes the current ReVooks source. The source code and dependency list are available at <https://github.com/Kdroidwin/ReVooks>. For questions, use the repository's issue tracker.

## 日本語

ReVooksは、本棚、リンクしたファイルの場所、読書位置、タグ、しおり、リーダー設定を通常は端末内に保存します。広告、アクセス解析、クラッシュ報告のSDKは含めていません。

ユーザーが選んだ機能に応じて、青空文庫・多読へのアクセス、公開小説サイトの閲覧、辞書や任意モデルのダウンロード、単語音声、OCRサーバーや本棚サーバーへの接続などで通信します。相手のサービスには、処理に必要なリクエスト内容が送られ、そのサービスのプライバシーポリシーに従って扱われます。ReVooks運営者のアカウントサービスへ読書履歴を定期送信する機能はありません。

Komga、Kavita、OCR、翻訳などのサーバーを設定した場合、そのサーバーには利用機能に必要なデータが送られます。読書進捗の同期を有効にすると、設定したサーバーへ進捗が送信されます。バックアップはユーザーが書き出しを実行するか自動バックアップを有効にした場合に作成され、選択した保存先に保存されます。

Androidのファイルタブは、端末上のファイルを読むためにストレージ権限を使います。リンク登録した本は元の場所に置かれます。通常のインポートでは、表示される説明に沿ってアプリ内ライブラリへコピーまたは変換します。

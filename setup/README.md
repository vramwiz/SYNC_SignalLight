# SYNC_SignalLight の配布ファイル作成

make_release_zip.bat は、既存の SYNC_SignalLight.auf2 から SYNC_SignalLight.zip を作成し、SYNC_SignalLight.catalog.json の最終バージョンに本体の XXH3-128 を設定します。実行前にカタログ末尾へ配布タグと公開日（`YYYY-MM-DD`）を追加し、新しいバージョンの `XXH3_128` を空欄にします。

標準の参照先は C:\ProgramData\aviutl2\Plugin\SYNC_SignalLight です。xxhsum.exe は Win64\Dependencies\xxHash-0.8.4 に配置するか、PATH へ登録します。[xxHash v0.8.4 Windows 版](https://github.com/Cyan4973/xxHash/releases/tag/v0.8.4)

~~~bat
setup\make_release_zip.bat
~~~

検証済みの Release AUF2 を別フォルダーに保存した場合は、そのフォルダーを指定します。ハッシュ計算ツールのパスも指定できます。

~~~bat
setup\make_release_zip.bat -ReleaseDirectory "D:\Release\SYNC_SignalLight" -XxhsumPath "D:\Tools\xxhsum.exe"
~~~

ZIP には SYNC_SignalLight フォルダーが入り、本体、ルートの README、ライセンス、共通基盤の由来を同梱します。GitHub Release には `SYNC_SignalLight.zip` と更新済みの `SYNC_SignalLight.catalog.json` を添付します。カタログはこのフォルダーを Plugin 配下に配置し、アンインストール時には同じ製品専用フォルダーを削除します。

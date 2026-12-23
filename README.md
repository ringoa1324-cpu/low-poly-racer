# 瀬戸内グランプリ (Low Poly Racer)

Godot 4.8で作ったローポリゴン3Dレースゲームです。海と島々を眺める沿岸コースで、ライバル5台と3周レースをします。

遊ぶ: https://ringoa1324-cpu.github.io/low-poly-racer/

## 操作

- スマホ: 画面の `<` `>` `アクセル` `ブレーキ` `ブースト` ボタン、`一時停止`、`復帰` でコース復帰。音のオン/オフはタイトル画面で切り替えられます
- パソコン: 矢印キー / WASDでアクセル・ブレーキ・ハンドル、Space / Shiftでブースト、Enterで開始・再開、Rでコース復帰、P / Escで一時停止、Tでオートアクセル切替、Mで音オン/オフ

## 開発

Godot 4.8で `project.godot` を開くと編集・再生できます。
`main` ブランチへpushすると、GitHub ActionsがWeb版を書き出してGitHub Pagesへ公開します。

日本語UIのフォントは、Noto Sans CJK JP Bold（SIL Open Font License 1.1、出典: https://github.com/notofonts/noto-cjk ）を使用文字だけにサブセット化し、base64テキストとして `jp_font.gd` に埋め込んでいます。

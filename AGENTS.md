# AGENTS.md

`CLAUDE.md` 指向本文件。

- 用中文简明回复；不确定产品或命名决定先问主人。
- 仅当主人明确说「发」才发布到 `main` / `latest`；不 force push；CI 默认 `shots=false`。
- GPL-3.0：不抄 AGPL/GPL 代码或素材，Apache-2.0 改编须在 `README.md` 致谢；不提交密钥、公司 logo、用户照片或个人信息（署名写 `lllhr94`）。
- 改动后运行 `python3 tools/lint.py` 及相关单测；英文原子提交。

## Agent skills

### Issue tracker

Issues 和 spec 记在 GitHub Issues（`lllhr94/Clio`），用 `gh` CLI。See `docs/agents/issue-tracker.md`.

### Domain docs

单上下文：根目录 `GLOSSARY.md` + `docs/adr/`。See `docs/agents/domain.md`.

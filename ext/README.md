# K8sToolbox 扩展目录

把 `*.sh` 放进来就会被自动加载，命令出现在帮助、补全和交互菜单里。

```bash
k8stoolbox extend new mytool   # 生成骨架（默认落在 ~/.k8stoolbox/ext/）
k8stoolbox extend list         # 看已加载的扩展
k8stoolbox extend doc          # 开发要点
k8stoolbox api                 # 公开 API
```

查找顺序：本目录 → `$K8TB_EXT_DIR` → `~/.k8stoolbox/ext`。

示例见 [example-hello.sh](example-hello.sh)。

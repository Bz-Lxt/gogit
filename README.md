# gogit

自研对象存储、索引、引用与提交图，HTTP 暴露健康检查与读写入口。

时钟默认 Asia/Shanghai。数据目录由 `DATA_DIR` 指定，重启后从快照或 WAL 恢复。

```bash
docker compose up -d --wait
curl -sf http://127.0.0.1:18132/health
```

不要把本仓做成桌面工具或业务中台。

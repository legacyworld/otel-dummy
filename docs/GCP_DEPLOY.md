# GCP VM で Elastic Cloud 向けに常駐実行する

GCP VM(Terraform)+ systemd + venv で `start.sh` を常駐させ、承認UI(`server.py`, :3000)を
Elastic Cloud の Workflow から呼べるようにする。

## 構成
- `gcp/` … Terraform(Ubuntu 24.04 / e2-medium / 固定外部IP / IAP SSH / tcp:3000 を許可)
- `deploy/setup_vm.sh` … VM 上の初期設定(専用ユーザー `otel`、`/opt/otel-dummy`、venv、systemd)
- `deploy/otel-dummy.service` … `start.sh` / `stop.sh` を呼ぶ systemd ユニット
- `deploy/render_workflows.sh` … `RCA*.yml` の `host-1:3000` を VM の外部IPに、`X-Auth-Token` ヘッダ付きで変換
- 認証: `.env` の `APPROVAL_TOKEN` を設定したときだけ `server.py` が検証(未設定=従来どおり認証なし)。ブラウザ用の `/` `/approval` と `/health` は常に認証なし

## 1. .env を用意(ローカル)
```bash
# 接続情報は手元の環境変数/ヘルパーから生成(.env.example を編集してもよい)。中身は表示しない
eval "$(/path/to/es-env.sh '<クラスタ名>')"
{
  echo "ELASTIC_URL=$ELASTIC_URL"
  echo "KIBANA_URL=$KIBANA_URL"
  echo "ELASTIC_API_KEY=$ELASTIC_API_KEY"
  echo "APPROVAL_TOKEN=$(openssl rand -hex 24)"
} > .env && chmod 600 .env
```
`APPROVAL_BASE_URL` は VM 作成後(手順2)にわかる外部IPで追記する。

## 2. VM 作成
```bash
cd gcp
# terraform.tfvars に project_id / vm_name / owner / team / keep_until を書く(gitignore 済み)
terraform init && terraform apply
terraform output                      # external_ip / approval_ui_url / ssh_command / scp_env_command
```
- 承認UIの送信元は既定で全開放(`approval_source_ranges`)。認証は APPROVAL_TOKEN で行う。絞るなら `-var 'approval_source_ranges=["x.x.x.x/32"]'`。
- 外部IPは固定(`google_compute_address`)。`terraform destroy` で解放される。

## 3. .env を VM へ送る(IAP 経由 scp。Terraform 変数や metadata には入れない)
```bash
echo "APPROVAL_BASE_URL=$(cd gcp && terraform output -raw approval_ui_url)" >> .env
$(cd gcp && terraform output -raw scp_env_command)     # -> VM の /tmp/otel-dummy.env
```

## 4. VM 上でセットアップ
```bash
$(cd gcp && terraform output -raw ssh_command)
# VM 内:
sudo git clone https://github.com/legacyworld/otel-dummy.git /opt/otel-dummy   # 再実行時は setup_vm.sh が pull
sudo REPO_REF=<ブランチ名> bash /opt/otel-dummy/deploy/setup_vm.sh
```
`setup_vm.sh` は `.env` を `/opt/otel-dummy/.env`(0600, otel 所有)に配置し、`/tmp/otel-dummy.env` を削除し、
venv に fastapi / uvicorn を入れて `otel-dummy.service` を enable --now する。
`create_rule.sh` は `RULE_MODE=auto`(Universal Rule v2 が使えれば v2、なければ classic)で動く。

## 5. Workflow の登録
```bash
./deploy/render_workflows.sh        # .env の APPROVAL_BASE_URL / APPROVAL_TOKEN を使用 -> deploy/rendered/*.yml
```
`deploy/rendered/` の YAML を Kibana の Workflows に登録する(トークンを含むためコミット不可・gitignore 済み)。
承認画面はブラウザで `http://<外部IP>:3000/approval` を開く(トークン不要)。
トークンが必要なのは Workflow が呼ぶ API(`/approval_requests` `/remediate_service` `/scale_service`)だけ。
手順5〜6は `deploy/register_workflows.sh` で自動化できる(Kibana の Workflow をレンダリング済み YAML で更新)。

## 運用
```bash
systemctl status otel-dummy          # 状態
sudo systemctl restart otel-dummy    # 再起動(start.sh 再実行。冪等)
sudo systemctl stop otel-dummy       # 停止(stop.sh)
tail -f /opt/otel-dummy/logs/{generate,server}.log
curl -s localhost:3000/health        # /health は認証なし
```
- `Type=oneshot` のため、generate.py / uvicorn が落ちても自動再起動はしない。その場合は `restart` する。
- `.env` を差し替えたら `sudo systemctl restart otel-dummy`。
- 古いアラートを消してルールを作り直す(v2 のみ): `sudo -u otel RESET_ALERTS=1 bash /opt/otel-dummy/create_rule.sh`
  (ルールを無効化 → そのルールのアラートを削除 → 元の有効/無効に戻す。`DRY_RUN=1` で事前確認できる)
- 全プロセスが同時に 401 になったら: アクションポリシー登録の失敗による APIキー失効(Kibana の不具合。`repro/README.md`)を疑う。`grep WARN /opt/otel-dummy/create_rule.log` で確認し、APIキーを再発行して `.env` を差し替える。
- 片付け: `cd gcp && terraform destroy`。

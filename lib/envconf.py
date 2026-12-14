"""Python 側の接続設定ローダ。lib/env.sh を source した結果(ES_URL / KIBANA_URL / AUTH_HEADER)を返す。
環境ごとの違いは env.sh だけが知っている(ロジックを二重に持たない)。"""
import functools
import os
import subprocess

ENV_SH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "env.sh")
_CMD = '. "$1" && printf "%s\\0" "$ES_URL" "$KIBANA_URL" "$AUTH_HEADER"'


@functools.lru_cache(maxsize=None)
def load_env():
    r = subprocess.run(["bash", "-c", _CMD, "bash", ENV_SH], capture_output=True, check=False)
    if r.returncode != 0:
        raise RuntimeError("failed to load connection settings: " + r.stderr.decode().strip())
    es_url, kibana_url, auth_header = r.stdout.decode().split("\0")[:3]
    return {"ES_URL": es_url, "KIBANA_URL": kibana_url, "AUTH_HEADER": auth_header}

"""Publish and consume a short-lived kubeadm token without logging it."""
import base64
import datetime
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ADMIN = "/etc/kubernetes/admin.conf"
KUBELET = "/etc/kubernetes/kubelet.conf"
TOKEN_PATTERN = re.compile(r"[a-z0-9]{6}\.[a-z0-9]{16}")
HASH_PATTERN = re.compile(r"sha256:[a-f0-9]{64}")


def run(*args, input_data=None, timeout=45):
    return subprocess.run(
        args, input=input_data, capture_output=True, check=True, timeout=timeout
    ).stdout


def kubectl(config, *args):
    return run("kubectl", "--kubeconfig", config, "--request-timeout=8s", *args)


def retry(action, seconds=240):
    deadline = time.monotonic() + seconds
    while True:
        try:
            return action()
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError):
            if time.monotonic() >= deadline:
                raise
            time.sleep(5)


def request_json(url, headers, method="GET", body=None, allow_missing=False):
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        # Metadata and vault requests originate on Azure VMs and go directly to their endpoints.
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(request, timeout=10) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if allow_missing and error.code == 404:
            return None
        raise RuntimeError(f"Azure endpoint returned HTTP {error.code}") from None


def vault(config, body=None, allow_missing=False):
    query = urllib.parse.urlencode({"api-version": "2018-02-01", "resource": "https://vault.azure.net"})
    identity = request_json(
        f"http://169.254.169.254/metadata/identity/oauth2/token?{query}",
        {"Metadata": "true"},
    )
    url = f"{config['vault_uri'].rstrip('/')}/secrets/{config['secret_name']}?api-version=7.4"
    return request_json(
        url,
        {"Authorization": f"Bearer {identity['access_token']}", "Content-Type": "application/json"},
        method="PUT" if body is not None else "GET",
        body=json.dumps(body).encode() if body is not None else None,
        allow_missing=allow_missing,
    )


def endpoint_matches(kubeconfig, endpoint):
    config = json.loads(kubectl(kubeconfig, "config", "view", "--minify", "-o", "json"))
    return config["clusters"][0]["cluster"]["server"] == f"https://{endpoint}"


def ca_hash():
    ca_pem = run("openssl", "x509", "-in", "/etc/kubernetes/pki/ca.crt", "-pubkey", "-noout")
    der = run("openssl", "pkey", "-pubin", "-outform", "DER", input_data=ca_pem)
    return "sha256:" + hashlib.sha256(der).hexdigest()


def valid_payload(value, endpoint, minimum_lifetime=0):
    return (
        value.get("endpoint") == endpoint
        and TOKEN_PATTERN.fullmatch(value.get("token", "")) is not None
        and HASH_PATTERN.fullmatch(value.get("ca_hash", "")) is not None
        and value.get("expires_at", 0) > time.time() + minimum_lifetime
    )


def token_still_valid(value):
    token_id, token_secret = value["token"].split(".")
    raw = kubectl(
        ADMIN, "-n", "kube-system", "get", "secret", f"bootstrap-token-{token_id}",
        "--ignore-not-found", "-o", "json",
    )
    if not raw:
        return False
    secret = json.loads(raw)["data"]
    expiration = datetime.datetime.fromisoformat(
        base64.b64decode(secret.get("expiration", "")).decode().replace("Z", "+00:00")
    )
    return (
        base64.b64decode(secret.get("token-secret", "")).decode() == token_secret
        and base64.b64decode(secret.get("usage-bootstrap-authentication", "")) == b"true"
        and base64.b64decode(secret.get("usage-bootstrap-signing", "")) == b"true"
        and expiration.timestamp() > time.time() + 300
    )


def publish(config):
    if not endpoint_matches(ADMIN, config["endpoint"]):
        raise RuntimeError("The existing kubeconfig points to a different control plane.")
    kubectl(ADMIN, "get", "--raw=/readyz")
    fingerprint = ca_hash()
    stored = retry(lambda: vault(config, allow_missing=True))
    if stored:
        try:
            old = json.loads(stored["value"])
            if valid_payload(old, config["endpoint"], 300) and old["ca_hash"] == fingerprint:
                if token_still_valid(old):
                    print("Reusing a valid bootstrap token for this control plane.")
                    return
        except (ValueError, KeyError, TypeError):
            pass

    token = run("kubeadm", "token", "create", "--ttl", "30m", "--kubeconfig", ADMIN).decode().strip()
    if not TOKEN_PATTERN.fullmatch(token):
        raise RuntimeError("kubeadm did not return a bootstrap token.")
    payload = {
        "endpoint": config["endpoint"],
        "token": token,
        "ca_hash": fingerprint,
        "expires_at": int(time.time()) + 1740,
    }
    body = {"value": json.dumps(payload), "attributes": {"exp": payload["expires_at"]}}
    retry(lambda: vault(config, body=body))
    print("Published a short-lived bootstrap token to Key Vault.")


def wait_ready(config):
    def check():
        node = json.loads(kubectl(KUBELET, "get", "node", config["worker_name"], "-o", "json"))
        if not any(item["type"] == "Ready" and item["status"] == "True"
                   for item in node["status"]["conditions"]):
            raise RuntimeError("Worker is registered but not Ready.")
    retry(check, 300)


def join(config):
    run("cloud-init", "status", "--wait", timeout=900)
    if Path(KUBELET).exists():
        if not endpoint_matches(KUBELET, config["endpoint"]):
            raise RuntimeError("Worker is already configured for a different control plane.")
    else:
        def read_payload():
            response = vault(config, allow_missing=True)
            data = json.loads(response["value"]) if response else {}
            if not valid_payload(data, config["endpoint"], 60):
                raise RuntimeError("No current bootstrap token for the expected control plane.")
            return data

        payload = retry(read_payload)
        settings = {
            "apiVersion": "kubeadm.k8s.io/v1beta4",
            "kind": "JoinConfiguration",
            "discovery": {"bootstrapToken": {
                "apiServerEndpoint": payload["endpoint"],
                "token": payload["token"],
                "caCertHashes": [payload["ca_hash"]],
            }},
            "nodeRegistration": {
                "name": config["worker_name"],
                "criSocket": "unix:///run/containerd/containerd.sock",
            },
        }
        with tempfile.TemporaryDirectory(prefix="kubeadm-enrollment-") as directory:
            path = Path(directory) / "join.json"
            path.write_text(json.dumps(settings))
            path.chmod(0o600)
            run("kubeadm", "join", "--config", str(path), timeout=300)
    wait_ready(config)
    print(f"{config['worker_name']} is Ready.")


def main():
    operation, encoded = sys.argv[1:]
    config = json.loads(base64.b64decode(encoded))
    if operation == "publish":
        publish(config)
    elif operation == "join":
        join(config)
    else:
        raise ValueError("Unknown enrollment operation.")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Never include subprocess output, HTTP bodies, or configuration in extension logs.
        safe_details = str(error) if isinstance(error, RuntimeError) else type(error).__name__
        print(f"Worker enrollment failed: {safe_details}", file=sys.stderr)
        sys.exit(1)

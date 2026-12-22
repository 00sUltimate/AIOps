"""Write a docker --env-file from the host config and the keys it names in a Secrets Manager JSON secret on stdin."""
import json
import sys


def render(config, secret):
    if not isinstance(secret, dict):
        raise ValueError("The secret must be a JSON object")
    env = dict(config["environment"])
    for name, key in config["secret_env"].items():
        value = secret.get(key)
        if not (isinstance(value, str) and value):
            raise ValueError(f"{key} must be a non-empty string in the secret")
        if name in env:
            raise ValueError(f"{name} is set both as plain environment and from the secret")
        env[name] = value
    for name, value in env.items():
        # 값은 오류 메시지에 넣지 않는다. 비밀값일 수 있다.
        if any(char in value for char in "\r\n\0"):
            raise ValueError(f"{name} must not contain line breaks")
    return "".join(f"{name}={value}\n" for name, value in env.items())


if __name__ == "__main__":
    try:
        with open(sys.argv[1], encoding="utf-8") as config_file:
            config = json.load(config_file)
        sys.stdout.write(render(config, json.load(sys.stdin)))
    except ValueError as error:
        sys.exit(str(error))

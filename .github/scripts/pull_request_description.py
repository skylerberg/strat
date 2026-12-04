import json
import subprocess


def splice(body: str, name: str, section: str) -> str:
    begin_marker = f"<!-- {name} -->"
    end_marker = f"<!-- /{name} -->"
    block = f"{begin_marker}\n{section}\n{end_marker}"
    begin = body.find(begin_marker)
    if begin == -1:
        text = body.rstrip()
        return f"{text}\n\n{block}" if text else block
    end = body.find(end_marker, begin)
    suffix = "" if end == -1 else body[end + len(end_marker) :]
    return body[:begin] + block + suffix


def write_section(pull_request: str, name: str, section: str) -> None:
    endpoint = f"repos/{{owner}}/{{repo}}/pulls/{pull_request}"
    response = subprocess.run(["gh", "api", endpoint], stdout=subprocess.PIPE, check=True).stdout
    body = json.loads(response)["body"] or ""
    updated = splice(body, name, section)
    if updated != body:
        request = json.dumps({"body": updated}).encode()
        subprocess.run(
            ["gh", "api", "--method", "PATCH", endpoint, "--input", "-", "--silent"],
            input=request,
            stdout=subprocess.PIPE,
            check=True,
        )

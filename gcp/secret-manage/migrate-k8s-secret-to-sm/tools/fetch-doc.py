#!/usr/bin/env python3
"""Fetch a Google Cloud / public doc page and extract readable text (main article only).

Usage: fetch-doc.py <url> [max_chars]
"""
import re
import sys
import urllib.request

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/124 Safari/537.36"


def get(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Language": "en"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode("utf-8", "ignore")


def extract(html: str) -> str:
    # keep only the main article body
    m = re.search(r"<article[\s\S]*?</article>", html)
    body = m.group(0) if m else html
    # drop noise
    body = re.sub(r"<(script|style|svg|nav|footer)\b[\s\S]*?</\1>", " ", body, flags=re.I)
    # code blocks -> fenced
    body = re.sub(r"<pre[^>]*>([\s\S]*?)</pre>",
                  lambda mm: "\n\n```\n" + re.sub(r"<[^>]+>", "", mm.group(1)) + "\n```\n", body, flags=re.I)
    # headings
    for lvl in range(1, 7):
        body = re.sub(r"<h%d[^>]*>" % lvl, "\n\n" + "#" * lvl + " ", body, flags=re.I)
        body = re.sub(r"</h%d>" % lvl, "\n", body, flags=re.I)
    body = re.sub(r"<li[^>]*>", "\n- ", body, flags=re.I)
    body = re.sub(r"</(p|tr|div|li|ul|ol)>", "\n", body, flags=re.I)
    body = re.sub(r"<br[^>]*>", "\n", body, flags=re.I)
    body = re.sub(r"<[^>]+>", "", body)
    body = (body.replace("&nbsp;", " ").replace("&amp;", "&").replace("&lt;", "<")
                .replace("&gt;", ">").replace("&quot;", '"').replace("&#39;", "'"))
    body = re.sub(r"[ \t]+", " ", body)
    body = re.sub(r"\n{3,}", "\n\n", body)
    return body.strip()


def main() -> None:
    url = sys.argv[1]
    limit = int(sys.argv[2]) if len(sys.argv) > 2 else 20000
    text = extract(get(url))
    print(text[:limit])


if __name__ == "__main__":
    main()

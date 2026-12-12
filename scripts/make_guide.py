#!/usr/bin/env python3
"""Make data/guide_<lang>.html from README.<lang>.md -- the user guide the program opens from 帮助 → 使用说明.

The repository's guides are one standalone page per language, made from the README: the build and license sections
are left out, the pictures are inlined (base64), and the formulas are MathML. The formulas in README.md are LaTeX;
their MathML is taken from data/guide_en.html, where the same formulas already are MathML (a translation keeps them
unchanged, so the order is the same).

    python scripts/make_guide.py --lang ja          # data/guide_ja.html from README.ja.md
    python scripts/make_guide.py --lang en --self-test
                                                   # data/guide_en.generated.html from README.md, then complain if its
                                                   # text differs from data/guide_en.html (the guide generator's check)

No third-party packages: the Markdown used by the READMEs (headings, paragraphs, lists, tables, images, links,
inline code, bold and italic) is read here.
"""
import base64
import html
import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "data")
DROP_SECTIONS = ("Build from source", "License and attribution", "ソースからのビルド", "ライセンスと帰属")
# the language switcher at the top of the README ("**English** | [简体中文](README.zh-CN.md)"): the guide has a page of
# its own for each language instead
DROP_LINE = re.compile(r"^\*\*(English|简体中文|日本語)\*\*\s*\|")

MATH = re.compile(r"<math\b[^>]*>.*?</math>", re.S)
FORMULA_BLOCK = re.compile(r'<div class="formula">.*?</div>', re.S)
EQNO = re.compile(r'<span class="eqno">.*?</span>', re.S)


# ---- the formulas ----------------------------------------------------------------------------------------------------
def guide_math():
    """(block formulas, inline formulas) from data/guide_en.html, each a piece of HTML."""
    text = io.open(os.path.join(DATA, "guide_en.html"), encoding="utf-8").read()
    blocks, inline = [], []
    for m in FORMULA_BLOCK.finditer(text):
        blocks.append(m.group(0))
    rest = FORMULA_BLOCK.sub("", text)
    for m in MATH.finditer(rest):
        inline.append(m.group(0))
    return blocks, inline


# ---- Markdown --------------------------------------------------------------------------------------------------------
SENTINEL = re.compile(r"\x01(\d+)\x01")
ESCAPE = {"&": "&amp;", "<": "&lt;", ">": "&gt;"}


def esc(s):
    return html.escape(s, quote=False)


def is_cjk(ch):
    return ch and ("\u3040" <= ch <= "\u30ff" or "\u3400" <= ch <= "\u9fff" or "\uff00" <= ch <= "\uffef")


def join_lines(lines):
    """The lines of one paragraph, joined: a space, unless two Japanese (Chinese) characters meet."""
    out = ""
    for line in lines:
        if not out:
            out = line
            continue
        if is_cjk(out[-1]) and is_cjk(line[0]):
            out += line
        else:
            out += " " + line
    return out


def image_file(src):
    """The picture a Markdown image points at (the Japanese guide falls back on the English pictures)."""
    for candidate in (src, src.replace("/ja/", "/en/")):
        path = os.path.join(ROOT, candidate)
        if os.path.exists(path):
            return path
    return None


class Markdown:
    def __init__(self, blocks, inline, lang="en"):
        self.lang = lang
        self.blocks = blocks
        self.inline_math = inline
        self.bi = 0
        self.mi = 0
        self.tokens = []

    def token(self, html_piece):
        self.tokens.append(html_piece)
        return "\x01%d\x01" % (len(self.tokens) - 1)

    def next_block_math(self):
        if self.bi >= len(self.blocks):
            raise SystemExit("the guide's formulas are exhausted (the translation changed the formulas?)")
        piece = self.blocks[self.bi]
        self.bi += 1
        return piece

    def next_inline_math(self):
        if self.mi >= len(self.inline_math):
            raise SystemExit("the guide's inline formulas are exhausted (the translation changed the formulas?)")
        piece = self.inline_math[self.mi]
        self.mi += 1
        return piece

    # -- inline
    def inline(self, text):
        """One run of text with inline Markdown, as HTML."""
        out, i = [], 0
        # code spans first: nothing inside is Markdown
        parts = re.split(r"(`+)(.+?)\1", text, flags=re.S)
        while i < len(parts):
            if i + 2 < len(parts) and parts[i + 1].startswith("`"):
                out.append(self.plain(parts[i]))
                out.append(self.token("<code>" + html.escape(parts[i + 2], quote=False) + "</code>"))
                i += 3
            else:
                out.append(self.plain(parts[i]))
                i += 1
        return "".join(out)

    def plain(self, text):
        """Images, links, inline math and emphasis in a run of text (everything but code spans)."""
        out = []
        pos = 0
        special = re.compile(r"!\[[^\]]*\]\([^)]*\)|\[[^\]]+\]\([^)]*\)|\$[^$\n]+\$|\*\*.+?\*\*"
                             r"|<(sup|sub|small)>[^<]*</\1>", re.S)
        for m in special.finditer(text):
            out.append(self.token_escape(text[pos:m.start()]))
            piece = m.group(0)
            pos = m.end()
            if piece.startswith("!["):
                alt, src = re.match(r"!\[([^\]]*)\]\(([^)]*)\)", piece).groups()
                path = image_file(src)
                if path is None:
                    out.append(self.token_escape(alt))
                    continue
                mime = "image/svg+xml" if path.lower().endswith(".svg") else "image/png"
                data = base64.b64encode(io.open(path, "rb").read()).decode("ascii")
                out.append(self.token('<img alt="%s" src="data:%s;base64,%s">' % (html.escape(alt, quote=True), mime, data)))
            elif piece.startswith("["):
                label, href = re.match(r"\[([^\]]+)\]\(([^)]*)\)", piece).groups()
                out.append(self.token('<a href="%s">%s</a>' % (html.escape(href, quote=True), self.inline(label))))
            elif piece.startswith("$"):
                out.append(self.token(self.next_inline_math()))
            elif re.match(r"<(sup|sub|small)>", piece):
                tag = re.match(r"<(sup|sub|small)>", piece).group(1)
                inner = re.sub(r"^<[^>]+>|</[^>]+>$", "", piece)
                out.append(self.token("<%s>%s</%s>" % (tag, esc(inner), tag)))
            elif piece.startswith("**"):
                out.append(self.token("<b>" + self.inline(piece[2:-2]) + "</b>"))

        out.append(self.token_escape(text[pos:]))
        return "".join(out)

    def token_escape(self, s):
        return esc(s)

    # -- blocks
    def render(self, text):
        lines = text.split("\n")
        out = []
        i = 0
        para = []

        def flush():
            if para:
                # a bare link (the demo video): the guide shows a link with a name, not the address
                if len(para) == 1 and re.match(r"^https?://\S+$", para[0]):
                    label = "▶ デモ動画（GitHub で再生）" if self.lang == "ja" else "▶ Demo video (plays on GitHub)"
                    out.append('<p><a href="%s">%s</a></p>' % (html.escape(para[0], quote=True), label))
                else:
                    out.append("<p>" + self.inline(join_lines(para)) + "</p>")
                para.clear()

        while i < len(lines):
            line = lines[i]
            stripped = line.strip()
            if not stripped:
                flush()
                i += 1
                continue
            if stripped.startswith("```"):
                flush()
                fence = stripped[:3]
                body = []
                i += 1
                while i < len(lines) and not lines[i].strip().startswith(fence):
                    body.append(lines[i])
                    i += 1
                i += 1
                out.append("<pre><code>" + esc("\n".join(body)) + "</code></pre>")
                continue
            heading = re.match(r"^(#{1,6})\s+(.*)$", stripped)
            if heading:
                flush()
                level = len(heading.group(1))
                out.append("<h%d>" % level + self.inline(heading.group(2)) + "</h%d>" % level)
                i += 1
                continue
            if stripped == "$$":
                flush()
                body = []
                i += 1
                while i < len(lines) and lines[i].strip() != "$$":
                    body.append(lines[i])
                    i += 1
                i += 1
                out.append(self.next_block_math())
                continue
            if stripped in ("---", "***", "___"):
                flush()
                out.append("<hr>")
                i += 1
                continue
            if stripped.startswith("|") and i + 1 < len(lines) and re.match(r"^\|[\s:|-]+\|$", lines[i + 1].strip()):
                flush()
                header = [c.strip() for c in stripped.strip("|").split("|")]
                i += 2
                rows = []
                while i < len(lines) and lines[i].strip().startswith("|"):
                    rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")])
                    i += 1
                cells = "".join("<th>" + self.inline(c) + "</th>" for c in header)
                body = "".join("<tr>" + "".join("<td>" + self.inline(c) + "</td>" for c in row) + "</tr>" for row in rows)
                out.append("<table><tr>" + cells + "</tr>" + body + "</table>")
                continue
            item = re.match(r"^(\s*)([-*+]|\d+\.)\s+(.*)$", line)
            if item:
                flush()
                ordered = item.group(2).endswith(".") and item.group(2)[0].isdigit()
                tag = "ol" if ordered else "ul"
                items = []
                while i < len(lines):
                    m = re.match(r"^(\s*)([-*+]|\d+\.)\s+(.*)$", lines[i])
                    if not m:
                        break
                    body = [m.group(3)]
                    i += 1
                    while i < len(lines) and lines[i].strip() and not re.match(r"^(\s*)([-*+]|\d+\.)\s+", lines[i]) \
                            and lines[i].startswith("  "):
                        body.append(lines[i].strip())
                        i += 1
                    items.append("<li>" + self.inline(join_lines(body)) + "</li>")
                out.append("<%s>" % tag + "".join(items) + "</%s>" % tag)
                continue
            para.append(stripped)
            i += 1
        flush()
        return self.restore("\n".join(out))

    def restore(self, text):
        """Put back what the tokens stand for (a token's own HTML can hold tokens, so twice for safety)."""
        for _ in range(4):
            text = SENTINEL.sub(lambda m: self.tokens[int(m.group(1))], text)
        return text


def drop_sections(text):
    """The guide leaves the build and license sections out (they are for the repository, not for the program)."""
    lines = text.split("\n")
    out, dropping = [], False
    for line in lines:
        if re.match(r"^##\s+", line):
            dropping = any(line.strip().endswith(s) for s in DROP_SECTIONS)
        if not dropping and not DROP_LINE.match(line.strip()):
            out.append(line)
    return "\n".join(out)


def page(lang, body):
    template = io.open(os.path.join(DATA, "guide_en.html"), encoding="utf-8").read()
    head, rest = template.split("<body>", 1)
    title = "Disc Diffraction Studio ユーザーガイド" if lang == "ja" else "Disc Diffraction Studio User guide"
    head = re.sub(r"<html lang=\"[^\"]*\">", '<html lang="%s">' % lang, head)
    head = re.sub(r"<title>.*?</title>", "<title>" + html.escape(title) + "</title>", head, flags=re.S)
    if lang == "ja":                      # a font stack with the Japanese faces first
        head = head.replace('font: 16px/1.8 system-ui, "Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", sans-serif;',
                            'font: 16px/1.8 system-ui, "Yu Gothic UI", "Meiryo UI", Meiryo, '
                            '"Hiragino Kaku Gothic ProN", "Microsoft YaHei UI", sans-serif;')
    return head + "<body>\n<main>\n" + body + "\n</main>\n</body>\n</html>\n"


def text_of(html_text):
    """The visible text of a page, for the self test (tags dropped, whitespace collapsed)."""
    body = html_text.split("<body>", 1)[-1]
    body = re.sub(r"<[^>]+>", "", body)
    body = html.unescape(body)
    return re.sub(r"\s+", " ", body).strip()


def main():
    args = sys.argv[1:]
    lang = "ja"
    if "--lang" in args:
        lang = args[args.index("--lang") + 1]
    readme = os.path.join(ROOT, "README.%s.md" % lang if lang != "en" else "README.md")
    if not os.path.exists(readme):
        raise SystemExit("no %s" % readme)
    source = drop_sections(io.open(readme, encoding="utf-8").read())
    blocks, inline = guide_math()
    body = Markdown(blocks, inline, lang).render(source)
    out = page(lang, body)
    if "--self-test" in args:
        generated = os.path.join(DATA, "guide_%s.generated.html" % lang)
    else:
        generated = os.path.join(DATA, "guide_%s.html" % lang)
    io.open(generated, "w", encoding="utf-8", newline="\n").write(out)
    print("wrote %s (%d bytes, %d block and %d inline formulas)" % (
        generated, len(out.encode()), len(blocks), len(inline)))
    if "--self-test" in args:
        reference = io.open(os.path.join(DATA, "guide_en.html"), encoding="utf-8").read()
        a, b = text_of(reference), text_of(out)
        if a == b:
            print("self test: the text is identical to data/guide_en.html")
            return 0
        # show where it first differs
        for k in range(min(len(a), len(b))):
            if a[k] != b[k]:
                print("self test: text differs at %d:\n  guide_en.html: %r\n  generated:     %r"
                      % (k, a[k:k + 120], b[k:k + 120]))
                break
        print("self test: the text differs (lengths %d and %d)" % (len(a), len(b)))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

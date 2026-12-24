#!/usr/bin/env python3
"""Builds the Phone Mirror website.

Puts every page in website/pages/ into the shared layout, fills in the facts of the current
download (version, size, fingerprint), and writes the finished site to dist/site/ together
with the download itself. Only Python's standard library is used.

    python3 website/build.py          # after ./release.sh has made dist/Phone-Mirror.dmg
"""

import hashlib
import html
import json
import pathlib
import plistlib
import re
import shutil
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE = ROOT / "website"
OUT = ROOT / "dist" / "site"
DMG = ROOT / "dist" / "Phone-Mirror.dmg"
INFO = ROOT / "Resources" / "Info.plist"

SITE_URL = "https://www.phonemirror.in"      # where the site lives (the address whose certificate works)

# The website's own support buttons: the link in the top bar and in the footer, and Razorpay's button at the top of
# the home page. Off, because the site is on Vercel's free plan, which is for personal or non-commercial use only, and
# whether a support button is allowed there isn't settled: ask Vercel before setting this to True. This one word decides
# about all of it, also about Razorpay's place in vercel.json. The Support button in the app has nothing to do with it.
SUPPORT_ON_WEBSITE = False
RAZORPAY = "https://cdn.razorpay.com"        # where Razorpay's button comes from: the only address it needs

# The Apple logo shown on the "Download for Mac" buttons ({{apple}} in a page).
APPLE = ('<svg class="apple" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12.152 6.896c-.948 0-2.415'
         '-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 '
         '3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 '
         '1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559'
         '-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83'
         '-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701"/></svg>')
DOWNLOAD = "/download/Phone-Mirror.dmg"      # the download's address on the site

# What search engines may do with a page, unless the page says otherwise (robots: in the block at its top).
ROBOTS = "index, follow, max-image-preview:large, max-snippet:-1, max-video-preview:-1"

# The app in one sentence and as a list, for search engines and AI assistants (see schema() below).
# Like everything on the site, it may only say what the app does today.
SUMMARY = ("Phone Mirror is a Mac menu bar app for Android screen mirroring. It shows your Android phone's "
           "screen in a window on your Mac, over a USB cable or Wi-Fi, and you control the phone with the "
           "Mac's keyboard and pointer. It opens phone apps in their own windows or from the Dock, and shares files both ways with Quick Share, like AirDrop. "
           "It is built on scrcpy, so it works like scrcpy for Mac without the Terminal.")
FEATURES = [
    "A compact menu bar panel with labeled switches, six video quality presets and Liquid Glass on macOS 26 and later",
    "Guided setup for USB, Wi-Fi or receiving files only",
    "Timed Quick Share visibility for ten minutes, an hour or until quit",
    "Mirror an Android phone's screen in a window on the Mac, over a USB cable or Wi-Fi",
    "Control the phone with the Mac's keyboard and pointer, and copy and paste between the two",
    "Pair without a cable on Android 11 or newer, with a QR code or a pairing code",
    "Receive files from the phone with Quick Share, like AirDrop, with no cable and nothing installed on the phone",
    "Send files, a text or a link from the Mac to the phone with Quick Share",
    "Drag files and folders both ways between the Mac and the phone",
    "Take screenshots of the phone and record its screen as a video, with a timer and a pause",
    "Mini Mirror: the phone in a small window that stays in a corner",
    "Recent Photos: the phone's newest pictures to drag out, and previews with the space bar",
    "Copy Text: reads the words on the phone's screen, on the Mac",
    "Presentation mode with a pen, a highlighter and arrows",
    "Open phone apps in their own Mac windows (Android 10 or newer), from the Dock, or several at once as a workspace",
    "Show the phone's notifications on the Mac, off until switched on (Android 11 or newer)",
    "A toolbar next to the mirror, and keyboard shortcuts that work from every app",
    "Show and record the phone's camera in a Mac window (Android 12 or newer)",
    "Pocket mode: the phone's own screen stays dark while you use it from the Mac",
    "Wireless over home Wi-Fi or the phone's own hotspot",
    "Live frame rate, connection quality and the phone's battery in the menu",
    "Built on scrcpy and adb, both included: nothing else to install",
    "No account. It only goes online for an anonymous usage count and a daily look for a new version; "
    "both can be switched off. A new version is downloaded only after a click on Update Now",
]
# Other places that are about the same app and the same maker: they help search engines and AI
# assistants see that these pages belong together. Only pages the owner controls or is listed on.
REPOSITORY = "https://github.com/Divasdev/phone-mirror"
APP_ELSEWHERE = [REPOSITORY, "https://www.producthunt.com/products/phone-mirror"]
MAKER_ELSEWHERE = ["https://github.com/Divasdev"]
FIRST_RELEASE = "2026-10-13"   # the day the site and the download went public


def fill(text, values):
    """Replaces {{name}} with its value. An unknown name stops the build."""
    def swap(match):
        name = match.group(1)
        if name not in values:
            sys.exit(f"Unknown placeholder {{{{{name}}}}}")
        return values[name]
    return re.sub(r"\{\{(\w+)\}\}", swap, text)


def support_parts(text):
    """Leaves out everything marked as belonging to the website's support buttons, or, with the buttons on, only
    the marks. A page marks it with <!-- support --> … <!-- /support -->, the stylesheet and the script with
    /* support */ … /* /support */."""
    begin, end = r"(?:<!--|/\*) support (?:-->|\*/)", r"(?:<!--|/\*) /support (?:-->|\*/)"
    if SUPPORT_ON_WEBSITE:
        return re.sub(rf"[ \t]*(?:{begin}|{end})\n?", "", text)
    return re.sub(rf"[ \t]*{begin}.*?{end}\n?", "", text, flags=re.S)


def match_policy():
    """vercel.json tells browsers which outside addresses the pages may use. Razorpay's is in it only while its
    button is on the site, so this rewrites that one line when SUPPORT_ON_WEBSITE was changed."""
    file = ROOT / "vercel.json"
    without, with_button = "connect-src 'self';", f"connect-src 'self' {RAZORPAY}; frame-src {RAZORPAY};"
    before = file.read_text()
    after = before.replace(with_button, without)
    if without not in after or RAZORPAY in after:
        sys.exit("vercel.json: the Content-Security-Policy isn't the one build.py knows (match_policy).")
    if SUPPORT_ON_WEBSITE:
        after = after.replace(without, with_button)
    if after != before:
        file.write_text(after)
        print("vercel.json now matches SUPPORT_ON_WEBSITE. Commit it together with public/.")


def minify_css(css):
    """Makes the stylesheet smaller without changing what it means: comments and line breaks
    go, and so do the spaces around braces and semicolons and after colons and commas."""
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
    css = re.sub(r"\s+", " ", css)
    css = re.sub(r" ?([{};]) ?", r"\1", css)
    css = re.sub(r"([:,]) ", r"\1", css)
    return css.replace(";}", "}").strip()


def head_extras(about):
    """Lines for a page's <head> that only that page needs (set in the block at its top):
      italic: yes        the page shows the italic heading font above the fold
      lcp: /assets/...   the page's biggest picture, so the browser fetches it first"""
    lines = []
    if about.get("italic") == "yes":
        lines.append('<link rel="preload" href="/assets/fonts/InstrumentSerif-Italic.woff2" as="font" '
                     'type="font/woff2" crossorigin>')
    if about.get("lcp"):
        lines.append(f'<link rel="preload" href="{about["lcp"]}" as="image" fetchpriority="high">')
    return "".join(line + "\n" for line in lines)


def plain(piece):
    """The words of a piece of a page, without its tags."""
    words = re.sub(r"<[^>]+>", " ", piece)
    words = re.sub(r"\s+", " ", html.unescape(words)).strip()
    return re.sub(r" ([.,:;!?)])", r"\1", words)


def questions(body):
    """The questions and answers in a page's question lists (class "faq"), in plain words."""
    found = []
    for block in re.findall(r'<div class="faq">(.*?)</div>', body, re.S):
        for question, answer in re.findall(r"<summary>(.*?)</summary>(.*?)</details>", block, re.S):
            found.append((plain(question), plain(answer)))
    return found


def steps(body):
    """The numbered steps of a page's guide (class "card step"): each one's heading and its words.
    A step whose words only make sense with its picture or its lists says it again in data-howto."""
    found = []
    pattern = r'<div class="card step[^"]*"(?: data-howto="([^"]*)")?>\s*<div class="words">(.*?)</div>'
    for told, words in re.findall(pattern, body, re.S):
        name = plain(re.search(r"<h3>(.*?)</h3>", words, re.S).group(1))
        text = html.unescape(told) or " ".join(plain(p) for p in re.findall(r"<p>(.*?)</p>", words, re.S))
        found.append((name, text))
    return found


def schema(about, body, facts, changed):
    """What a page is, in the form search engines and AI assistants read (schema.org as JSON-LD).
    Set in the block at the top of a page:
      schema: app        the page presents the app itself (home, download)
      crumb: Name        the page's name in the trail "Phone Mirror > Name"
      howto: Title       the page's guide steps are the answer to this "how to"
    Questions and steps are read from the page's own words, so this never says more than the page.
    There is no price and there are no ratings in it, on purpose."""
    if "noindex" in about.get("robots", ""):
        return ""
    site, app, maker = SITE_URL + "/#website", SITE_URL + "/#app", SITE_URL + "/#maker"
    url = SITE_URL + about["path"]
    page = {"@type": "WebPage", "@id": url, "url": url, "name": about["title"],
            "description": about["description"], "inLanguage": "en", "dateModified": changed,
            "isPartOf": {"@id": site},
            "primaryImageOfPage": {"@type": "ImageObject", "url": SITE_URL + "/assets/og.png",
                                   "width": 1200, "height": 630}}
    graph = [
        {"@type": "WebSite", "@id": site, "url": SITE_URL + "/", "name": "Phone Mirror",
         "alternateName": ["PhoneMirror", "phonemirror.in"], "description": SUMMARY, "inLanguage": "en",
         "publisher": {"@id": maker}},
        {"@type": "Person", "@id": maker, "name": "Divas Sharma", "url": SITE_URL + "/",
         "sameAs": MAKER_ELSEWHERE},
        page,
    ]

    if about.get("schema") == "app":
        page["about"] = {"@id": app}
        graph.append({
            "@type": "SoftwareApplication", "@id": app, "name": "Phone Mirror", "alternateName": "PhoneMirror",
            "description": SUMMARY, "url": SITE_URL + "/", "applicationCategory": "UtilitiesApplication",
            "operatingSystem": "macOS 14 or later", "processorRequirements": "Apple Silicon (M1 and newer)",
            "softwareRequirements": "An Android phone with Android 5 or newer",
            "softwareVersion": facts["version"], "fileSize": facts["size"],
            "downloadUrl": SITE_URL + DOWNLOAD, "installUrl": SITE_URL + "/download/",
            "softwareHelp": {"@type": "CreativeWork", "url": SITE_URL + "/setup/"},
            "featureList": FEATURES, "image": SITE_URL + "/assets/icon.png",
            "screenshot": [SITE_URL + "/assets/phone-files.png", SITE_URL + "/assets/quick-share.png",
                           SITE_URL + "/assets/getting-started.png"],
            "datePublished": FIRST_RELEASE, "dateModified": changed,
            "releaseNotes": SITE_URL + "/download/#new", "sameAs": APP_ELSEWHERE,
            "isBasedOn": {"@type": "SoftwareApplication", "name": "scrcpy",
                          "url": "https://github.com/Genymobile/scrcpy"},
            "author": {"@id": maker}, "publisher": {"@id": maker}})

    asked = questions(body)
    if asked:
        page["@type"] = ["WebPage", "FAQPage"]
        page["mainEntity"] = [{"@type": "Question", "name": question,
                               "acceptedAnswer": {"@type": "Answer", "text": answer}}
                              for question, answer in asked]

    if about.get("howto"):
        graph.append({
            "@type": "HowTo", "@id": url + "#howto", "name": about["howto"], "inLanguage": "en",
            "mainEntityOfPage": {"@id": url},
            "step": [{"@type": "HowToStep", "position": number, "name": name, "text": text}
                     for number, (name, text) in enumerate(steps(body), 1)]})

    if about.get("crumb"):
        page["breadcrumb"] = {"@id": url + "#trail"}
        graph.append({
            "@type": "BreadcrumbList", "@id": url + "#trail",
            "itemListElement": [
                {"@type": "ListItem", "position": 1, "name": "Phone Mirror", "item": SITE_URL + "/"},
                {"@type": "ListItem", "position": 2, "name": about["crumb"], "item": url}]})

    data = json.dumps({"@context": "https://schema.org", "@graph": graph}, ensure_ascii=False,
                      separators=(",", ":"))
    return '<script type="application/ld+json">' + data.replace("</", "<\\/") + "</script>\n"


def version_file(version, build_number):
    """/version.json: what the app's "new version" window reads once a day. It is made from
    website/whats-new.json and the app's own Info.plist, so it always describes the download that
    is on the site. The app checks every value again; this only stops mistakes early."""
    news = json.loads((SITE / "whats-new.json").read_text())
    if news["version"] != version:
        sys.exit(f"website/whats-new.json describes {news['version']}, but the app is {version}. "
                 "Write what is new in this version there first.")
    headline, lines = news["headline"].strip(), [line.strip() for line in news["news"]]
    if not (0 < len(headline) <= 100) or not (0 < len(lines) <= 8) or any(not 0 < len(l) <= 140 for l in lines):
        sys.exit("website/whats-new.json: headline up to 100 characters, 1 to 8 news lines of up to 140.")
    return json.dumps({"version": version, "build": build_number, "important": bool(news.get("important", False)),
                       "headline": headline, "news": lines, **signed_download()}, ensure_ascii=False, indent=2) + "\n"


def signed_download():
    """The size, fingerprint and signature release.sh wrote for "Update Now". Left out if they don't
    belong to this very download: the app then offers the download page instead."""
    file = DMG.with_name("update.json")
    if not file.exists():
        print("Note: dist/update.json is missing, so this version can't be installed with Update Now.")
        return {}
    signed = json.loads(file.read_text())
    if signed["sha256"] != hashlib.sha256(DMG.read_bytes()).hexdigest():
        sys.exit("dist/update.json belongs to another download. Run ./release.sh again.")
    return {key: signed[key] for key in ("size", "sha256", "signature")}


def main():
    if not DMG.exists():
        sys.exit("Run ./release.sh first: dist/Phone-Mirror.dmg is not there yet.")

    with open(INFO, "rb") as file:
        info = plistlib.load(file)
    version, build_number = info["CFBundleShortVersionString"], int(info["CFBundleVersion"])
    inside = DMG.with_name("VERSION")
    if not inside.exists() or inside.read_text().split() != [version, str(build_number)]:
        sys.exit(f"dist/Phone-Mirror.dmg is not version {version} (build {build_number}). Run ./release.sh first.")
    data = DMG.read_bytes()
    facts = {
        "version": version,
        "size": f"{round(len(data) / 1_048_576)} MB",
        "sha256": hashlib.sha256(data).hexdigest(),
        "download": DOWNLOAD,
        "apple": APPLE,
        "site_url": SITE_URL,
        "year": time.strftime("%Y"),
        "build": time.strftime("%Y%m%d%H%M"),   # makes browsers fetch the fresh script after a rebuild
    }
    # "New in …" on the download page, from the same file as the app's update window.
    facts["whatsnew"] = "".join(f"<li>{html.escape(line)}</li>"
                                for line in json.loads(version_file(version, build_number))["news"])

    match_policy()
    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(SITE / "static", OUT)
    script = OUT / "assets" / "site.js"
    script.write_text(support_parts(script.read_text()))

    # The stylesheet travels inside every page: one request fewer before anything can be shown.
    facts["css"] = minify_css(support_parts((OUT / "assets" / "site.css").read_text()))
    (OUT / "assets" / "site.css").unlink()

    layout = support_parts((SITE / "layout.html").read_text())
    paths = []
    for page in sorted((SITE / "pages").glob("*.html")):
        text = support_parts(page.read_text())
        # The day this page last changed: its own words, the frame around them, or the download it describes.
        changed = time.strftime("%Y-%m-%d", time.localtime(max(
            file.stat().st_mtime for file in (page, SITE / "layout.html", DMG))))
        header = re.match(r"\s*<!--(.*?)-->", text, re.S)
        if not header:
            sys.exit(f"{page.name} has no title/description/path block at the top")
        about = dict(line.split(":", 1) for line in header.group(1).strip().splitlines())
        about = {key.strip(): value.strip() for key, value in about.items()}
        body = fill(text[header.end():], facts)
        finished = fill(layout, {"robots": ROBOTS, **facts, **about, "head": head_extras(about),
                                 "schema": schema(about, body, facts, changed), "content": body})
        # People download a program here: nothing from outside may run on these pages.
        outside = re.findall(r'<script[^>]+src="(?!/)[^"]*"', finished)
        if outside:
            sys.exit(f"{page.name} loads a script from another site: {outside}")
        if not SUPPORT_ON_WEBSITE and "razorpay.com" in finished + script.read_text():
            sys.exit(f"{page.name} still leads to Razorpay although SUPPORT_ON_WEBSITE is off: mark that part.")

        path = about["path"]
        target = OUT / (path.lstrip("/") + "index.html" if path.endswith("/") else path.lstrip("/"))
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(finished)
        if about.get("nav") != "none":
            paths.append((path, changed))

    # The download itself, and the small files search engines and hosts look for.
    (OUT / "download").mkdir(exist_ok=True)
    shutil.copy2(DMG, OUT / DOWNLOAD.lstrip("/"))
    (OUT / "download" / "SHA256SUMS.txt").write_text(f"{facts['sha256']}  Phone-Mirror.dmg\n")
    (OUT / "version.json").write_text(version_file(version, build_number))
    (OUT / "robots.txt").write_text(f"User-agent: *\nAllow: /\nSitemap: {SITE_URL}/sitemap.xml\n")
    (OUT / "sitemap.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        + "".join(f"  <url><loc>{SITE_URL}{path}</loc><lastmod>{changed}</lastmod></url>\n"
                  for path, changed in sorted(paths)) + "</urlset>\n")
    # The site in plain words for AI assistants (the llms.txt convention).
    (OUT / "llms.txt").write_text(fill((SITE / "llms.txt").read_text(), facts))
    (OUT / ".nojekyll").write_text("")

    print(f"Built dist/site: version {facts['version']}, {facts['size']}, {len(paths)} pages")


if __name__ == "__main__":
    main()

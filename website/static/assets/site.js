// Phone Mirror website. Small helpers only: every page works without this file.

// Vercel Web Analytics' queue (it used to be an inline script; the site's security policy allows
// no inline scripts). This file runs before /_vercel/insights/script.js because it comes first.
window.va = window.va || function () { (window.vaq = window.vaq || []).push(arguments); };

/* support */
// Razorpay's "Support Phone Mirror" button in the hero. Their own script would only add this frame, but it
// would run inside this page, next to the download button. So the page adds the same frame by itself, and
// nothing from outside runs here. Added after everything else, so that it never slows the page down.
var support = document.querySelector(".razorpay-embed-btn");
if (support) {
  var addSupport = function () {
    var frame = document.createElement("iframe"), data = support.dataset;
    frame.src = "https://cdn.razorpay.com/static/embed_btn/embed.html?" + ["url", "text", "color", "size"].map(function (key) {
      return key + "=" + encodeURIComponent(data[key]);
    }).join("&") + "&referrer=" + encodeURIComponent(location.origin + "/");
    frame.title = "Support Phone Mirror (Razorpay)";
    frame.width = 270;
    frame.height = 100;
    frame.scrolling = "no";
    // It may show its button and open the payment page in a new tab. It can't move this page elsewhere.
    frame.setAttribute("sandbox", "allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox");
    frame.addEventListener("load", function () { support.classList.add("ready"); });
    // Asked first, because a frame that is blocked or can't be reached "loads" too: as a grey box over the link.
    fetch(frame.src, { mode: "no-cors" }).then(function () { support.appendChild(frame); }, function () {});
  };
  if (document.readyState === "complete") { addSupport(); } else { window.addEventListener("load", addSupport); }
}
/* /support */

// "Download" buttons start the download, then show the page that explains how to open it.
document.querySelectorAll("a[data-then]").forEach(function (link) {
  link.addEventListener("click", function () {
    var next = link.getAttribute("data-then");
    setTimeout(function () { window.location.href = next; }, 900);
  });
});

// The "Copy" button next to the download's fingerprint.
document.querySelectorAll("button[data-copy]").forEach(function (button) {
  button.addEventListener("click", function () {
    var text = document.querySelector(button.getAttribute("data-copy")).textContent.trim();
    navigator.clipboard.writeText(text).then(function () {
      var before = button.textContent;
      button.textContent = "Copied";
      setTimeout(function () { button.textContent = before; }, 1600);
    });
  });
});

// Phone Mirror is a Mac app. On a phone or tablet: offer to send the link to the Mac (and hide the
// Mac download button in the hero). On any other computer: say it is a Mac app.
var ua = navigator.userAgent;
var onPhone = /Android|iPhone|iPad|iPod|Mobile/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
var notMac = document.querySelector("[data-not-mac]");
if (onPhone) {
  document.documentElement.classList.add("on-phone");
  document.querySelectorAll("[data-on-phone]").forEach(function (box) { box.classList.add("show"); });
} else if (notMac && !/Macintosh|Mac OS X/.test(ua)) {
  notMac.classList.add("show");
}

var MAC_LINK = "https://www.phonemirror.in/download/";
var MAC_TEXT = "Phone Mirror for my Mac: ";
document.querySelectorAll("[data-send-link]").forEach(function (button) {
  button.addEventListener("click", function () {
    if (navigator.share) {
      navigator.share({ title: "Phone Mirror", text: MAC_TEXT, url: MAC_LINK }).catch(function () {});
    } else {
      window.location.href = "https://wa.me/?text=" + encodeURIComponent(MAC_TEXT + MAC_LINK);
    }
  });
});
document.querySelectorAll("[data-copy-link]").forEach(function (button) {
  button.addEventListener("click", function () {
    var done = function () {
      var before = button.textContent;
      button.textContent = "Copied";
      setTimeout(function () { button.textContent = before; }, 1600);
    };
    if (navigator.clipboard) { navigator.clipboard.writeText(MAC_LINK).then(done, function () {}); }
    else { window.prompt("Copy this link:", MAC_LINK); }
  });
});

// The top bar is large at the top of the page and gets a little smaller with every bit of
// scrolling, until it is a small pill. --p goes from 0 (top) to 1 (scrolled SHRINK_OVER pixels);
// site.css turns that number into sizes.
var topBar = document.querySelector("header.top");
if (topBar) {
  var SHRINK_OVER = 420;
  var waiting = false;
  var resize = function () {
    waiting = false;
    var p = Math.min(1, Math.max(0, window.scrollY / SHRINK_OVER));
    topBar.style.setProperty("--p", p.toFixed(3));
  };
  window.addEventListener("scroll", function () {
    if (!waiting) { waiting = true; requestAnimationFrame(resize); }
  }, { passive: true });
  resize();
}

// The demo video on the home page.
//  - A short silent loop plays by itself while it is on screen (not for people who ask for less motion).
//  - The sound button swaps in the full film with music. Pressing it again turns the sound off and on.
//    When the film ends, the silent loop comes back.
//  - The other button pauses and resumes whichever one is showing.
var demo = document.querySelector("[data-demo]");
if (demo) {
  var loopVideo = demo.querySelector(".demo-loop");
  var filmVideo = demo.querySelector(".demo-film");
  var soundButton = demo.querySelector(".demo-sound");
  var soundLabel = soundButton.querySelector("span");
  var pauseButton = demo.querySelector(".demo-pause");
  var lessMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
  var pausedByPerson = lessMotion;   // with "reduce motion" on, nothing moves until asked
  var onScreen = false;

  var current = function () { return filmVideo.hidden ? loopVideo : filmVideo; };
  var play = function (video) { var started = video.play(); if (started) { started.catch(function () {}); } };

  var refresh = function () {
    var video = current();
    var sound = !filmVideo.hidden && !filmVideo.muted;
    demo.toggleAttribute("data-paused", video.paused);
    demo.toggleAttribute("data-sound", sound);
    soundButton.setAttribute("aria-pressed", sound ? "true" : "false");
    soundLabel.textContent = filmVideo.hidden ? "Play with sound" : (sound ? "Sound on" : "Sound off");
    pauseButton.setAttribute("aria-label", video.paused ? "Play the video" : "Pause the video");
  };

  var showLoop = function () {
    filmVideo.pause();
    filmVideo.hidden = true;
    loopVideo.hidden = false;
    if (onScreen && !pausedByPerson) { play(loopVideo); }
    refresh();
  };

  var showFilm = function () {
    loopVideo.pause();
    loopVideo.hidden = true;
    if (!filmVideo.poster && filmVideo.dataset.poster) { filmVideo.poster = filmVideo.dataset.poster; }
    filmVideo.hidden = false;
    filmVideo.muted = false;
    filmVideo.currentTime = 0;
    pausedByPerson = false;
    play(filmVideo);
    refresh();
  };

  soundButton.addEventListener("click", function () {
    if (filmVideo.hidden) { showFilm(); } else { filmVideo.muted = !filmVideo.muted; refresh(); }
  });
  pauseButton.addEventListener("click", function () {
    var video = current();
    pausedByPerson = !video.paused;
    if (video.paused) { play(video); } else { video.pause(); }
  });
  filmVideo.addEventListener("ended", showLoop);
  [loopVideo, filmVideo].forEach(function (video) {
    video.addEventListener("play", refresh);
    video.addEventListener("pause", refresh);
  });

  // Play only while the video is on screen.
  new IntersectionObserver(function (entries) {
    onScreen = entries[0].isIntersecting;
    var video = current();
    if (!onScreen) { video.pause(); } else if (!pausedByPerson) { play(video); }
  }, { threshold: 0.25 }).observe(demo);
  refresh();
}

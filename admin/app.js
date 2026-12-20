/* SAHAJ admin portal: Amazon Cognito sign-in + /admin/* API (no libraries, no build step).
 * config.js (written by infra/deploy.ps1) sets window.SAHAJ_ADMIN = { apiBase, region, userPoolClientId }.
 * All artisan-provided text is rendered with textContent, never innerHTML. */
(() => {
  "use strict";
  const cfg = window.SAHAJ_ADMIN || {};
  const $ = (id) => document.getElementById(id);
  const store = sessionStorage; // tokens last for this browser tab only

  // ------------------------------------------------------------ helpers
  function el(tag, props = {}, ...children) {
    const node = document.createElement(tag);
    for (const [k, v] of Object.entries(props)) {
      if (v == null || v === false) continue;
      if (k === "class") node.className = v;
      else if (k === "text") node.textContent = v;
      else if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
      else node.setAttribute(k, v);
    }
    for (const c of children.flat()) if (c != null) node.append(c instanceof Node ? c : document.createTextNode(String(c)));
    return node;
  }
  const inr = (n) => (n == null || n === "" ? "—" : "₹" + Number(n).toLocaleString("en-IN", { maximumFractionDigits: 0 }));
  const when = (iso) => (iso ? new Date(iso).toLocaleString("en-IN", { dateStyle: "medium", timeStyle: "short" }) : "—");
  const safeUrl = (u) => (typeof u === "string" && /^https?:\/\//.test(u) ? u : null);
  function toast(msg) {
    const t = $("toast");
    t.textContent = msg; t.hidden = false;
    clearTimeout(toast.timer); toast.timer = setTimeout(() => (t.hidden = true), 3200);
  }

  // ------------------------------------------------------------ Cognito (USER_PASSWORD_AUTH over HTTPS)
  async function cognito(action, payload) {
    const res = await fetch(`https://cognito-idp.${cfg.region}.amazonaws.com/`, {
      method: "POST",
      headers: { "Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": `AWSCognitoIdentityProviderService.${action}` },
      body: JSON.stringify(payload),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.message || "Sign-in failed.");
    return data;
  }
  function saveTokens(result, email) {
    store.setItem("idToken", result.IdToken);
    if (result.RefreshToken) store.setItem("refreshToken", result.RefreshToken);
    if (email) store.setItem("email", email);
  }
  function claims() {
    try {
      const part = (store.getItem("idToken") || "").split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      return JSON.parse(decodeURIComponent(escape(atob(part))));
    } catch { return null; }
  }
  function signedIn() { const c = claims(); return !!c && c.exp * 1000 > Date.now() - 60_000; }
  function isAdmin() { const g = (claims() || {})["cognito:groups"] || []; return g.includes("admins"); }
  async function refresh() {
    const token = store.getItem("refreshToken");
    if (!token) return false;
    try {
      const r = await cognito("InitiateAuth", { AuthFlow: "REFRESH_TOKEN_AUTH", ClientId: cfg.userPoolClientId, AuthParameters: { REFRESH_TOKEN: token } });
      saveTokens(r.AuthenticationResult);
      return true;
    } catch { return false; }
  }
  function signOut() { store.clear(); showLogin(); }

  let challenge = null;
  $("login-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const email = $("login-email").value.trim(), btn = e.submitter;
    $("login-error").textContent = ""; btn.disabled = true;
    try {
      const r = await cognito("InitiateAuth", { AuthFlow: "USER_PASSWORD_AUTH", ClientId: cfg.userPoolClientId,
        AuthParameters: { USERNAME: email, PASSWORD: $("login-password").value } });
      $("login-password").value = "";
      if (r.ChallengeName === "NEW_PASSWORD_REQUIRED") {
        challenge = { session: r.Session, username: (r.ChallengeParameters || {}).USER_ID_FOR_SRP || email, email };
        $("login-form").hidden = true; $("newpass-form").hidden = false; $("new-password").focus();
        return;
      }
      if (r.ChallengeName) throw new Error(`Unsupported sign-in step: ${r.ChallengeName}`);
      saveTokens(r.AuthenticationResult, email);
      start();
    } catch (err) { $("login-error").textContent = err.message; } finally { btn.disabled = false; }
  });
  $("newpass-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const btn = e.submitter; $("newpass-error").textContent = ""; btn.disabled = true;
    try {
      const r = await cognito("RespondToAuthChallenge", { ChallengeName: "NEW_PASSWORD_REQUIRED", ClientId: cfg.userPoolClientId,
        Session: challenge.session, ChallengeResponses: { USERNAME: challenge.username, NEW_PASSWORD: $("new-password").value } });
      $("new-password").value = "";
      saveTokens(r.AuthenticationResult, challenge.email);
      challenge = null; start();
    } catch (err) { $("newpass-error").textContent = err.message; } finally { btn.disabled = false; }
  });
  $("logout").addEventListener("click", signOut);

  // ------------------------------------------------------------ API
  async function api(path, { method = "GET", body } = {}, retried = false) {
    const res = await fetch(cfg.apiBase + path, {
      method,
      headers: { Authorization: `Bearer ${store.getItem("idToken") || ""}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (res.status === 401 && !retried && (await refresh())) return api(path, { method, body }, true);
    if (res.status === 401) { signOut(); throw new Error("Session expired. Please sign in again."); }
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || data.message || `Request failed (${res.status})`);
    return data;
  }

  // ------------------------------------------------------------ views
  function showLogin() {
    $("app-view").hidden = true; $("login-view").hidden = false;
    $("login-form").hidden = false; $("newpass-form").hidden = true;
  }
  function start() {
    if (!signedIn()) return showLogin();
    if (!isAdmin()) {
      store.clear(); showLogin();
      $("login-error").textContent = "This account is not in the admins group.";
      return;
    }
    $("login-view").hidden = true; $("app-view").hidden = false;
    $("who").textContent = (claims() || {}).email || store.getItem("email") || "";
    openTab(location.hash.slice(1) || "dashboard");
  }

  const loaders = { dashboard: loadDashboard, listings: loadListings, orders: loadOrders, artisans: loadArtisans };
  function openTab(name) {
    if (!loaders[name]) name = "dashboard";
    document.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b.dataset.tab === name));
    for (const key of Object.keys(loaders)) $(`tab-${key}`).hidden = key !== name;
    history.replaceState(null, "", `#${name}`);
    loaders[name]().catch((err) => toast(err.message));
  }
  $("tabs").addEventListener("click", (e) => { if (e.target.dataset.tab) openTab(e.target.dataset.tab); });

  // dashboard
  async function loadDashboard() {
    const s = await api("/admin/stats");
    const v = s.verification || {};
    const tiles = [
      [s.artisans, "Artisans"], [s.products, "Products"], [v.PENDING || 0, "Waiting for verification"],
      [v.VERIFIED || 0, "Verified (live for buyers)"], [v.REJECTED || 0, "Rejected"], [s.drafts, "Drafts"],
      [s.orders, "Orders"], [inr(s.orderValueInr), "Order value"],
    ];
    $("stats").replaceChildren(...tiles.map(([n, l]) => el("div", { class: "card stat" }, el("div", { class: "num", text: n ?? 0 }), el("div", { class: "lbl", text: l }))));
    const pending = v.PENDING || 0;
    $("pending-callout").hidden = pending === 0;
    $("pending-text").textContent = `${pending} listing${pending === 1 ? "" : "s"} waiting for verification.`;
  }
  $("go-pending").addEventListener("click", () => { listingFilter = "PENDING"; openTab("listings"); });

  // listings
  let listingFilter = "PENDING";
  let listingCache = [];
  $("listing-filters").addEventListener("click", (e) => {
    if (!e.target.dataset.v) return;
    listingFilter = e.target.dataset.v; loadListings().catch((err) => toast(err.message));
  });
  async function loadListings() {
    document.querySelectorAll("#listing-filters .chip").forEach((c) => c.classList.toggle("active", c.dataset.v === listingFilter));
    $("listings").replaceChildren(el("p", { class: "empty", text: "Loading…" }));
    const data = await api(`/admin/listings?verification=${encodeURIComponent(listingFilter)}`);
    listingCache = data.items || [];
    $("listings").replaceChildren(...(listingCache.length ? listingCache.map(listingCard) : [el("p", { class: "empty", text: "Nothing here." })]));
  }
  function listingCard(p, onChange = loadListings) {
    const key = { artisanPhone: p.artisanPhone, productId: p.productId };
    const desc = Array.isArray(p.descEn) ? p.descEn : [];
    const img = safeUrl(p.studioImageUrl) || safeUrl(p.rawImageUrl);
    const act = async (btn, fn) => { btn.disabled = true; try { await fn(); } catch (err) { toast(err.message); } finally { btn.disabled = false; } };
    const verify = (decision) => async (e) => {
      let note = "";
      if (decision === "REJECTED") {
        note = prompt("Reason for rejection (shown to the artisan):", "") || "";
        if (!note.trim()) return;
      }
      await act(e.target, async () => {
        await api("/admin/listings/verify", { method: "POST", body: { ...key, decision, note } });
        toast(decision === "VERIFIED" ? "Verified: now visible to buyers." : decision === "REJECTED" ? "Rejected." : "Moved back to review.");
        await onChange();
      });
    };
    const remove = async (e) => {
      if (!confirm(`Delete "${p.titleEn || p.productId}" permanently? This cannot be undone.`)) return;
      await act(e.target, async () => { await api("/admin/listings/delete", { method: "POST", body: key }); toast("Listing deleted."); await onChange(); });
    };
    const status = p.verificationStatus;
    return el("article", { class: "card listing" },
      img ? el("img", { src: img, alt: p.titleEn || "Product photo", loading: "lazy" }) : el("div", { class: "listing-noimg" }),
      el("div", { class: "body" },
        el("div", { class: "meta" },
          el("span", { class: `pill ${status}`, text: status.replace("_", " ") }),
          el("span", { class: "pill", text: p.category || "Uncategorised" }),
          p.aiSource ? el("span", { class: "pill", text: `AI: ${p.aiSource}` }) : null),
        el("h3", { text: p.titleEn || "(untitled)" }),
        p.titleLocal ? el("div", { class: "local", text: p.titleLocal }) : p.titleHi ? el("div", { class: "local", text: p.titleHi }) : null,
        el("div", { class: "price" }, inr(p.finalPrice ?? p.suggestedPriceOptimal), " ",
          el("small", { text: `AI range ${inr(p.suggestedPriceMin)}–${inr(p.suggestedPriceMax)}` })),
        desc.length ? el("ul", {}, desc.slice(0, 4).map((d) => el("li", { text: d }))) : null,
        el("div", { class: "muted", text: `Artisan ${p.artisanPhone} · ${p.material || ""} ${p.dimensions ? "· " + p.dimensions : ""}` }),
        el("div", { class: "muted", text: `Submitted ${when(p.approvedAt || p.createdAt)}${p.verifiedBy ? ` · reviewed by ${p.verifiedBy}` : ""}` }),
        status === "REJECTED" && p.verificationNote ? el("div", { class: "note", text: `Reason: ${p.verificationNote}` }) : null,
        safeUrl(p.readbackAudioUrl) ? el("audio", { controls: "", preload: "none", src: safeUrl(p.readbackAudioUrl) }) : null),
      el("div", { class: "actions" },
        status !== "VERIFIED" && status !== "NOT_SUBMITTED" ? el("button", { class: "btn ok", text: "Verify", onclick: verify("VERIFIED") }) : null,
        status !== "REJECTED" && status !== "NOT_SUBMITTED" ? el("button", { class: "btn danger", text: "Reject", onclick: verify("REJECTED") }) : null,
        status === "VERIFIED" || status === "REJECTED" ? el("button", { class: "btn ghost", text: "Back to review", onclick: verify("PENDING") }) : null,
        el("button", { class: "btn ghost", text: "Edit", onclick: () => openEdit(p, onChange) }),
        el("button", { class: "btn danger", text: "Delete", onclick: remove })));
  }

  // edit dialog
  let editing = null, afterEdit = loadListings;
  function openEdit(p, onChange = loadListings) {
    editing = p; afterEdit = onChange;
    const f = $("edit-form");
    for (const name of ["titleEn", "titleHi", "titleLocal", "category", "material", "dimensions"]) f.elements[name].value = p[name] || "";
    f.elements.finalPrice.value = p.finalPrice ?? p.suggestedPriceOptimal ?? "";
    f.elements.descEn.value = (Array.isArray(p.descEn) ? p.descEn : []).join("\n");
    $("edit-error").textContent = "";
    $("edit-dialog").showModal();
  }
  $("edit-form").addEventListener("submit", async (e) => {
    if (e.submitter?.value !== "save") return;
    e.preventDefault();
    const f = e.target, fields = {};
    for (const name of ["titleEn", "titleHi", "titleLocal", "category", "material", "dimensions"]) {
      if ((f.elements[name].value || "") !== (editing[name] || "")) fields[name] = f.elements[name].value;
    }
    const price = Number(f.elements.finalPrice.value);
    if (price && price !== Number(editing.finalPrice)) fields.finalPrice = price;
    const desc = f.elements.descEn.value.split("\n").map((s) => s.trim()).filter(Boolean);
    if (desc.join("\n") !== (editing.descEn || []).join("\n")) fields.descEn = desc;
    if (!Object.keys(fields).length) { $("edit-dialog").close(); return; }
    $("edit-save").disabled = true;
    try {
      await api("/admin/listings/update", { method: "POST", body: { artisanPhone: editing.artisanPhone, productId: editing.productId, fields } });
      $("edit-dialog").close(); toast("Listing updated."); await afterEdit();
    } catch (err) { $("edit-error").textContent = err.message; } finally { $("edit-save").disabled = false; }
  });

  // orders
  async function loadOrders() {
    const data = await api("/admin/orders");
    const statuses = data.statuses || [];
    const head = el("tr", {}, ["Order", "Artisan", "Buyer", "Product", "Qty", "Value", "Destination", "Status", "Tracking", "Proof", ""].map((h) => el("th", { text: h })));
    const rows = (data.items || []).map((o) => {
      const sel = el("select", {}, statuses.map((s) => el("option", { value: s, text: s.replaceAll("_", " "), selected: s === o.status ? "" : null })));
      const track = el("input", { value: o.trackingNumber || "", placeholder: "India Post ID", maxlength: "40" });
      const save = el("button", { class: "btn primary", text: "Save", onclick: async (e) => {
        e.target.disabled = true;
        try {
          await api("/admin/orders/status", { method: "POST", body: { artisanPhone: o.artisanPhone, orderId: o.orderId, status: sel.value, trackingNumber: track.value } });
          toast(`Order ${o.orderId}: ${sel.value.replaceAll("_", " ")}`);
        } catch (err) { toast(err.message); } finally { e.target.disabled = false; }
      } });
      const proof = safeUrl(o.dispatchPhotoUrl);
      return el("tr", {},
        el("td", { text: o.orderId }), el("td", { text: o.artisanPhone }), el("td", { text: o.buyerName || "" }),
        el("td", { text: o.productTitle || "" }), el("td", { text: o.quantity ?? "" }), el("td", { text: inr(o.totalAmountInr) }),
        el("td", { text: o.destination || "" }), el("td", {}, sel), el("td", {}, track),
        el("td", {}, proof ? el("a", { href: proof, target: "_blank", rel: "noopener", text: "Photo" }) : "—"),
        el("td", {}, save));
    });
    $("orders-table").replaceChildren(el("thead", {}, head), el("tbody", {}, rows.length ? rows : el("tr", {}, el("td", { colspan: "11", class: "empty", text: "No orders yet." }))));
  }

  // artisans
  const CRAFTS = { occ_weaver: "Handloom weaver", occ_potter: "Potter", occ_wood: "Wood and bamboo", occ_embroidery: "Embroidery and textile",
    occ_metal: "Metal and jewellery", occ_painter: "Folk painting" };
  const LANGS = { en: "English", hi: "Hindi", bn: "Bengali", te: "Telugu", mr: "Marathi", ta: "Tamil", ur: "Urdu", gu: "Gujarati", kn: "Kannada",
    or: "Odia", ml: "Malayalam", pa: "Punjabi", as: "Assamese", mai: "Maithili", sat: "Santali", ks: "Kashmiri", ne: "Nepali", sd: "Sindhi",
    kok: "Konkani", doi: "Dogri", mni: "Manipuri", brx: "Bodo", sa: "Sanskrit" };
  const craftName = (k) => CRAFTS[k] || k || "—";
  const langNames = (list) => (list || []).map((c) => LANGS[c] || c).join(", ") || "—";
  const ACCOUNT = { ACTIVE: "Active", BLOCKED: "Blocked", NO_ACCOUNT: "No login (test data)" };
  let artisanCache = [];

  async function loadArtisans() {
    showArtisanList();
    const data = await api("/admin/artisans");
    artisanCache = data.items || [];
    renderArtisans();
  }
  function renderArtisans() {
    const q = $("artisan-search").value.trim().toLowerCase();
    const list = artisanCache.filter((a) => !q || [a.name, a.artisanPhone, craftName(a.craft), a.district, a.state, langNames(a.languages)]
      .some((v) => String(v || "").toLowerCase().includes(q)));
    const head = el("tr", {}, ["Name", "Mobile", "Craft", "Languages", "Aadhaar", "Joined", "Products", "Verified", "Waiting", "Orders",
      "Order value", "Account", "Last active"].map((h) => el("th", { text: h })));
    const rows = list.map((a) => el("tr", { class: "clickable", tabindex: "0", title: "Open profile",
      onclick: () => openArtisan(a.artisanPhone), onkeydown: (e) => { if (e.key === "Enter") openArtisan(a.artisanPhone); } },
      el("td", { text: a.name || "—" }), el("td", { text: a.artisanPhone }), el("td", { text: craftName(a.craft) }),
      el("td", { text: langNames(a.languages) }), el("td", { text: a.aadhaarLast4 ? `XXXX XXXX ${a.aadhaarLast4}` : "—" }),
      el("td", { text: a.createdAt ? when(a.createdAt) : "—" }), el("td", { text: a.products }), el("td", { text: a.verified }),
      el("td", { text: a.pending }), el("td", { text: a.orders }), el("td", { text: inr(a.orderValueInr) }),
      el("td", {}, el("span", { class: `pill ${a.accountStatus}`, text: ACCOUNT[a.accountStatus] || a.accountStatus })),
      el("td", { text: when(a.lastActive) })));
    const empty = el("tr", {}, el("td", { colspan: "13", class: "empty", text: artisanCache.length ? "No match." : "No artisans yet." }));
    $("artisans-table").replaceChildren(el("thead", {}, head), el("tbody", {}, rows.length ? rows : empty));
  }
  $("artisan-search").addEventListener("input", renderArtisans);
  $("artisan-back").addEventListener("click", () => loadArtisans().catch((err) => toast(err.message)));
  function showArtisanList() { $("artisans-list").hidden = false; $("artisan-detail").hidden = true; }

  async function openArtisan(phone) {
    $("artisans-list").hidden = true; $("artisan-detail").hidden = false;
    $("artisan-profile").replaceChildren(el("p", { class: "empty", text: "Loading…" }));
    $("artisan-products").replaceChildren(); $("artisan-orders").replaceChildren();
    const reload = () => openArtisan(phone);
    let data;
    try { data = await api(`/admin/artisan?phone=${encodeURIComponent(phone)}`); } catch (err) { toast(err.message); return showArtisanList(); }
    const p = data.profile || {};
    const status = p.hasAccount ? p.accountStatus || "ACTIVE" : "NO_ACCOUNT";
    const toggle = async (e) => {
      const enable = status === "BLOCKED";
      const msg = enable ? `Unblock ${p.name || phone}? They can log in again.`
        : `Block ${p.name || phone}? They are signed out at once and cannot log in. Their listings stay as they are.`;
      if (!confirm(msg)) return;
      e.target.disabled = true;
      try { await api("/admin/artisans/status", { method: "POST", body: { artisanPhone: phone, enabled: enable } }); toast(enable ? "Unblocked." : "Blocked."); await reload(); }
      catch (err) { toast(err.message); e.target.disabled = false; }
    };
    const field = (label, value) => el("div", {}, el("div", { class: "muted", text: label }), el("div", { class: "value", text: value || "—" }));
    $("artisan-profile").replaceChildren(
      el("div", { class: "profile-head" },
        el("div", {}, el("h2", { text: p.name || "(no profile)" }), el("span", { class: `pill ${status}`, text: ACCOUNT[status] || status })),
        p.hasAccount ? el("button", { class: status === "BLOCKED" ? "btn ok" : "btn danger", text: status === "BLOCKED" ? "Unblock" : "Block", onclick: toggle }) : null),
      el("div", { class: "profile-grid" },
        field("Mobile", p.phone), field("Craft", craftName(p.craft)), field("App language", LANGS[p.language] || p.language),
        field("Aadhaar (masked)", p.aadhaarLast4 ? `XXXX XXXX ${p.aadhaarLast4}` : ""), field("District", [p.district, p.state].filter(Boolean).join(", ")),
        field("Joined", p.createdAt ? when(p.createdAt) : ""), field("Products", String((data.products || []).length)),
        field("Orders", String((data.orders || []).length))));
    const products = data.products || [];
    $("artisan-products").replaceChildren(...(products.length ? products.map((x) => listingCard(x, reload)) : [el("p", { class: "empty", text: "No products yet." })]));
    const orders = data.orders || [];
    const head = el("tr", {}, ["Order", "Buyer", "Product", "Qty", "Value", "Status", "Placed"].map((h) => el("th", { text: h })));
    const rows = orders.map((o) => el("tr", {}, el("td", { text: o.orderId }), el("td", { text: o.buyerName || "" }),
      el("td", { text: o.productTitle || o.productId || "" }), el("td", { text: o.quantity ?? "" }), el("td", { text: inr(o.totalAmountInr) }),
      el("td", {}, el("span", { class: "pill", text: String(o.status || "").replace(/_/g, " ") })), el("td", { text: when(o.createdAt) })));
    $("artisan-orders").replaceChildren(el("thead", {}, head), el("tbody", {}, rows.length ? rows : el("tr", {}, el("td", { colspan: "7", class: "empty", text: "No orders yet." }))));
  }

  // ------------------------------------------------------------ boot
  if (!cfg.apiBase || !cfg.userPoolClientId) {
    document.body.replaceChildren(el("p", { class: "empty", text: "config.js is missing. Deploy with infra/deploy.ps1." }));
    return;
  }
  start();
})();

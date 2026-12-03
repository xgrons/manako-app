// Demo source in the HikariManga JS contract, backed by the public MangaDex API.
// scrapeHome({query, page}, cookies, ua) — query: "popular" | "latest"
const API = "https://api.mangadex.org";
const COVERS = "https://uploads.mangadex.org/covers";
const LANGS = ["en"];
const RATINGS = "contentRating[]=safe&contentRating[]=suggestive";

// MangaDex's edge rejects browser user agents without a challenge, so use the native
// transport (Manako.fetch, URLSession with an honest app UA) instead of WebView fetch.
async function getJSON(url) {
  const doFetch = (window.Manako && window.Manako.fetch) || fetch;
  const r = await doFetch(url, { headers: { "Accept": "application/json" } });
  if (r.status === 403) { const e = new Error("CF_BLOCKED_403"); e.statusCode = 403; throw e; }
  if (!r.ok) throw new Error("HTTP " + r.status);
  return r.json();
}

function pickTitle(attrs) {
  const t = attrs.title || {};
  if (t.en) return t.en;
  const alt = (attrs.altTitles || []).find(a => a.en);
  return alt ? alt.en : (Object.values(t)[0] || "Untitled");
}

function toItem(m) {
  const cover = (m.relationships || []).find(r => r.type === "cover_art");
  const file = cover && cover.attributes && cover.attributes.fileName;
  return {
    title: pickTitle(m.attributes),
    url: "/manga/" + m.id,
    cover: file ? `${COVERS}/${m.id}/${file}.256.jpg` : null
  };
}

function langQuery() { return LANGS.map(l => "availableTranslatedLanguage[]=" + l).join("&"); }

const Scraper = {
  async scrapeHome({ query, page }, cookies, ua) {
    const limit = 30, offset = ((page || 1) - 1) * limit;
    const order = query === "latest" ? "order[latestUploadedChapter]=desc" : "order[followedCount]=desc";
    const j = await getJSON(`${API}/manga?limit=${limit}&offset=${offset}&${order}&includes[]=cover_art&${langQuery()}&${RATINGS}`);
    return { success: true, hasNext: offset + limit < j.total, data: j.data.map(toItem) };
  },

  async scrapeSearch(arg, cookies, ua, pageArg) {
    const query = typeof arg === "string" ? arg : arg.query;
    const page = typeof arg === "string" ? (pageArg || 1) : (arg.page || 1);
    const limit = 30, offset = (page - 1) * limit;
    const j = await getJSON(`${API}/manga?title=${encodeURIComponent(query)}&limit=${limit}&offset=${offset}&order[relevance]=desc&includes[]=cover_art&${RATINGS}`);
    return { success: true, hasNext: offset + limit < j.total, data: j.data.map(toItem) };
  },

  async scrapeDetails(url, cookies, ua) {
    const id = url.split("/").pop();
    const j = await getJSON(`${API}/manga/${id}?includes[]=cover_art&includes[]=author&includes[]=artist`);
    const m = j.data, a = m.attributes;
    const rel = m.relationships || [];
    const names = (type) => rel.filter(r => r.type === type && r.attributes).map(r => r.attributes.name).join(", ");
    return {
      success: true,
      data: {
        title: pickTitle(a),
        cover: toItem(m).cover,
        author: names("author"),
        artist: names("artist"),
        description: (a.description && (a.description.en || Object.values(a.description)[0])) || "",
        status: a.status,
        genres: (a.tags || []).map(t => t.attributes.name.en).filter(Boolean)
      }
    };
  },

  async scrapeChapters(url, cookies, ua) {
    const id = url.split("/").pop();
    const out = [];
    for (let offset = 0; offset < 2000; offset += 500) {
      const j = await getJSON(`${API}/manga/${id}/feed?limit=500&offset=${offset}&${LANGS.map(l => "translatedLanguage[]=" + l).join("&")}&order[chapter]=desc&includes[]=scanlation_group&${RATINGS}&contentRating[]=erotica&contentRating[]=pornographic`);
      for (const c of j.data) {
        const at = c.attributes;
        if (at.externalUrl || !at.pages) continue; // hosted elsewhere / no images
        const group = (c.relationships || []).find(r => r.type === "scanlation_group");
        out.push({
          name: (at.volume ? `Vol.${at.volume} ` : "") + (at.chapter ? `Ch.${at.chapter}` : "Oneshot") + (at.title ? ` - ${at.title}` : ""),
          url: "/chapter/" + c.id,
          number: at.chapter ? parseFloat(at.chapter) : 0,
          date: at.publishAt,
          scanlator: group && group.attributes ? group.attributes.name : null
        });
      }
      if (offset + 500 >= j.total) break;
    }
    return { success: true, data: out };
  },

  async scrapePages(url, cookies, ua) {
    const id = url.split("/").pop();
    const j = await getJSON(`${API}/at-home/server/${id}`);
    const base = j.baseUrl, h = j.chapter.hash;
    return { success: true, data: j.chapter.data.map(f => `${base}/data/${h}/${f}`) };
  }
};

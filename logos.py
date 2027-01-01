# Finds each chain's logo on Wikimedia Commons through Wikidata, and its licence there.
import json, os, re, time, urllib.parse, urllib.request
UA = {"User-Agent": "CartCrew/1.0"}
def get(url, raw=False):
    for i in range(7):
        try:
            b = urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=20).read()
            return b if raw else json.loads(b)
        except Exception as e:
            err = e; w = getattr(e, 'headers', None) and e.headers.get('Retry-After'); print('wait', url[:60], e, w, flush=True); time.sleep(min(60, int(w) if w and w.isdigit() else 8 * (i + 1)))
    raise err
NAMES = """Costco|H-E-B|Walmart|Target Corporation|Kroger|Whole Foods Market|Trader Joe's|Sam's Club|CVS Pharmacy|Walgreens|Rite Aid|Home Depot|The Home Depot|Lowe's|Best Buy|Ross Stores|TJ Maxx|Marshalls|Macy's|Kohl's|Old Navy|Gap Inc.|Nordstrom|IKEA|Aldi|Lidl|Publix|Safeway Inc.|Albertsons|Wegmans|Meijer|Sprouts Farmers Market|Food Lion|Dollar General|Dollar Tree|Family Dollar|7-Eleven|Ace Hardware|Petco|PetSmart|Burlington (department store)|JCPenney|Tesco|Sainsbury's|Asda|Morrisons|Waitrose|Marks & Spencer|Co-op Food|Iceland (supermarket)|Boots (company)|Superdrug|B&Q|Argos (retailer)|Primark|Next plc|Currys|Screwfix|Wickes|Poundland|H&M|Zara (retailer)|Uniqlo|DMart|Reliance Fresh|Reliance Retail|Reliance Digital|Big Bazaar|Spencer's Retail|More (store)|Nilgiris (supermarket)|Apollo Pharmacy|MedPlus|Croma (store)|Westside (department store)|Pantaloons|Shoppers Stop|Max Fashion|Lifestyle (department store)|Nature's Basket|Bata Corporation|Decathlon (retailer)|Lulu Hypermarket|Vijay Sales""".split("|")
q = lambda **k: urllib.parse.urlencode({"format": "json", "formatversion": "2", **k})
os.makedirs("out", exist_ok=True); rows = []
ids = {}
for i in range(0, len(NAMES), 40):
    part = NAMES[i:i+40]
    r = get("https://en.wikipedia.org/w/api.php?" + q(action="query", redirects="1", prop="pageprops", ppprop="wikibase_item", titles="|".join(part)))["query"]
    to = {x["from"]: x["to"] for x in r.get("normalized", []) + r.get("redirects", [])}
    pages = {p["title"]: p.get("pageprops", {}).get("wikibase_item") for p in r["pages"]}
    for n in part:
        t = n
        for _ in range(3): t = to.get(t, t)
        ids[n] = (pages.get(t), t)
    time.sleep(1)
qs = sorted({v[0] for v in ids.values() if v[0]}); logos = {}
for i in range(0, len(qs), 40):
    for k, e in get("https://www.wikidata.org/w/api.php?" + q(action="wbgetentities", props="claims", ids="|".join(qs[i:i+40])))["entities"].items():
        c = [x for x in e.get("claims", {}).get("P154", []) if x["rank"] != "deprecated"]
        c.sort(key=lambda x: (x["rank"] != "preferred", "P582" in x.get("qualifiers", {})))
        cand = [x["mainsnak"]["datavalue"]["value"] for x in c if "datavalue" in x["mainsnak"]]
        icon = [x["mainsnak"]["datavalue"]["value"] for p in ("P8972", "P2910") for x in e.get("claims", {}).get(p, []) if "datavalue" in x["mainsnak"]]
        logos[k] = (icon[:1] + cand[:2])
    time.sleep(1)
files = sorted({"File:" + f.replace("_", " ") for v in logos.values() for f in v}); info = {}
for i in range(0, len(files), 50):
    r = get("https://commons.wikimedia.org/w/api.php?" + q(action="query", prop="imageinfo", iiprop="url|extmetadata", iiurlwidth="250", titles="|".join(files[i:i+50])))["query"]
    for p in r["pages"]:
        if p.get("imageinfo"): info[p["title"]] = p["imageinfo"][0]
    time.sleep(2)
for n, (qid, t) in ids.items():
    if not logos.get(qid): rows.append([n, t, None]); continue
    for j, name in enumerate(logos[qid]):
        ii = info.get("File:" + name.replace("_", " "))
        if not ii: rows.append([n, t, name, "?"]); continue
        m = ii["extmetadata"]; f = re.sub(r"\W+", "_", n).strip("_").lower() + f"-{j}.png"
        try: open("out/" + f, "wb").write(get(ii["thumburl"], True))
        except Exception as e: f = "ERR " + str(e)
        rows.append([n, t, name, m.get("LicenseShortName", {}).get("value"), m.get("Restrictions", {}).get("value"), ii["descriptionurl"], f]); time.sleep(.5)
json.dump(rows, open("out/rows.json", "w"), indent=0)
for r in rows: print("LOGO", r)

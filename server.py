"""OmniTool backend v2 (FastAPI).
Database: SQLite by default; PostgreSQL (e.g. free Neon) when DATABASE_URL is set -> data survives restarts.
Run: uvicorn server:app --host 0.0.0.0 --port $PORT
"""
import base64, hashlib, hmac, io, os, re, secrets, sqlite3, subprocess, tempfile, time, uuid
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path

import jwt, pymupdf, qrcode
from fastapi import APIRouter, Depends, FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from PIL import Image
from pydantic import BaseModel
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import UploadFile

HERE = Path(__file__).parent
DB_PATH = Path(os.environ.get("OMNITOOL_DB", HERE / "omnitool.db"))
MEDIA = HERE / "media"; MEDIA.mkdir(exist_ok=True)
SECRET = os.environ.get("JWT_SECRET", "change-me-in-production")
DATABASE_URL = os.environ.get("DATABASE_URL", "")
PG = DATABASE_URL.startswith("postgres")
ENGINE_URL = os.environ.get("AUDIO_ENGINE_URL", "").rstrip("/")
ENGINE_KEY = os.environ.get("AUDIO_ENGINE_KEY", "")
TOKEN_SECONDS = 10 * 365 * 86400          # stay signed in for ~10 years
MAX_TRANSLATE_CHARS = 30000
now = lambda: datetime.now(timezone.utc).isoformat()

# ---------- database ----------
def q(sql, args=(), one=False):
    if PG:
        import psycopg2, psycopg2.extras
        conn = psycopg2.connect(DATABASE_URL)
        try:
            with conn, conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
                cur.execute(sql.replace("?", "%s"), args)
                rows = [dict(r) for r in cur.fetchall()] if cur.description else []
        finally:
            conn.close()
    else:
        c = sqlite3.connect(DB_PATH); c.row_factory = sqlite3.Row
        try:
            cur = c.execute(sql, args); c.commit()
            rows = [dict(r) for r in cur.fetchall()] if cur.description else []
        finally:
            c.close()
    return (rows[0] if rows else None) if one else rows

def init_db():
    for stmt in [
        "create table if not exists users(id text primary key, name text, currency text default 'INR', pw_hash text, created_at text)",
        "create table if not exists notes(id text primary key, user_id text, title text, content text, pinned int, color text, updated_at text)",
        "create table if not exists expenses(id text primary key, user_id text, title text, amount double precision, category text, kind text, date text, note text, created_at text)",
    ]:
        q(stmt)
    for stmt in ["alter table users add column pw_hash text", "alter table users add column created_at text",
                 "alter table expenses add column created_at text"]:
        try: q(stmt)
        except Exception: pass          # column already exists

init_db()

# ---------- passwords + auth ----------
def hash_pw(pw: str, salt: str | None = None) -> str:
    salt = salt or secrets.token_hex(16)
    dk = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(salt), 200_000).hex()
    return f"{salt}${dk}"

def check_pw(pw: str, stored: str) -> bool:
    try:
        return hmac.compare_digest(hash_pw(pw, stored.split("$")[0]), stored)
    except Exception:
        return False

_fails: dict[str, list[float]] = {}
def throttle(name: str):
    t = time.time(); arr = [x for x in _fails.get(name, []) if t - x < 300]
    _fails[name] = arr
    if len(arr) >= 8:
        raise HTTPException(429, "Too many wrong attempts. Please wait a few minutes and try again.")

def make_token(uid: str) -> str:
    return jwt.encode({"sub": uid, "exp": int(time.time()) + TOKEN_SECONDS}, SECRET, algorithm="HS256")

def public_user(u):
    return {"id": u["id"], "name": u["name"], "currency": u.get("currency") or "INR"}

def current_user(request: Request):
    h = request.headers.get("authorization", "")
    if not h.startswith("Bearer "):
        raise HTTPException(401, "Please sign in")
    try:
        uid = jwt.decode(h[7:], SECRET, algorithms=["HS256"])["sub"]
    except Exception:
        raise HTTPException(401, "Session expired")
    u = q("select * from users where id=?", (uid,), one=True)
    if not u:
        raise HTTPException(401, "Unknown user")
    return u

api = APIRouter(prefix="/api")

@api.api_route("/", methods=["GET", "HEAD"])
def health():
    return {"ok": True}

class AuthIn(BaseModel):
    name: str
    password: str

def clean_name(name: str) -> str:
    name = " ".join(name.split())
    if len(name) < 2 or len(name) > 40:
        raise HTTPException(400, "Name must be 2 to 40 characters")
    return name

def clean_pw(pw: str) -> str:
    if len(pw) < 4 or len(pw) > 100:
        raise HTTPException(400, "Password must be at least 4 characters")
    return pw

@api.post("/auth/register")
def register(b: AuthIn):
    name, pw = clean_name(b.name), clean_pw(b.password)
    u = q("select * from users where lower(name)=lower(?)", (name,), one=True)
    if u and u.get("pw_hash"):
        raise HTTPException(409, "That name is already taken. Log in, or choose another name.")
    if u:   # old account without a password: claim it
        q("update users set pw_hash=? where id=?", (hash_pw(pw), u["id"]))
    else:
        uid = str(uuid.uuid4())
        q("insert into users(id,name,currency,pw_hash,created_at) values(?,?,?,?,?)", (uid, name, "INR", hash_pw(pw), now()))
        u = q("select * from users where id=?", (uid,), one=True)
    return {"token": make_token(u["id"]), "user": public_user(u)}

@api.post("/auth/login")
def login(b: AuthIn):
    name = clean_name(b.name); throttle(name.lower())
    u = q("select * from users where lower(name)=lower(?)", (name,), one=True)
    if not u:
        raise HTTPException(404, "No account with that name. Tap “Create account” first.")
    if not u.get("pw_hash"):
        q("update users set pw_hash=? where id=?", (hash_pw(clean_pw(b.password)), u["id"]))
    elif not check_pw(b.password, u["pw_hash"]):
        _fails.setdefault(name.lower(), []).append(time.time())
        raise HTTPException(403, "Wrong password. Please try again.")
    return {"token": make_token(u["id"]), "user": public_user(u)}

@api.get("/auth/me")
def me(user=Depends(current_user)):
    return public_user(user)

class CurrencyIn(BaseModel):
    currency: str

@api.put("/auth/currency")
def set_currency(b: CurrencyIn, user=Depends(current_user)):
    q("update users set currency=? where id=?", (b.currency, user["id"]))
    return public_user(q("select * from users where id=?", (user["id"],), one=True))

# ---------- notes ----------
class NoteIn(BaseModel):
    title: str = ""
    content: str = ""
    pinned: bool = False
    color: str = "#E1EDE2"

def note_out(r):
    return {**r, "pinned": bool(r["pinned"])}

@api.get("/notes")
def list_notes(user=Depends(current_user)):
    rows = q("select * from notes where user_id=? order by pinned desc, updated_at desc", (user["id"],))
    return [note_out(r) for r in rows]

@api.post("/notes")
def add_note(b: NoteIn, user=Depends(current_user)):
    nid = str(uuid.uuid4())
    q("insert into notes values(?,?,?,?,?,?,?)", (nid, user["id"], b.title, b.content, int(b.pinned), b.color, now()))
    return note_out(q("select * from notes where id=?", (nid,), one=True))

@api.put("/notes/{nid}")
def edit_note(nid: str, b: NoteIn, user=Depends(current_user)):
    q("update notes set title=?,content=?,pinned=?,color=?,updated_at=? where id=? and user_id=?",
      (b.title, b.content, int(b.pinned), b.color, now(), nid, user["id"]))
    return {"ok": True}

@api.delete("/notes/{nid}")
def del_note(nid: str, user=Depends(current_user)):
    q("delete from notes where id=? and user_id=?", (nid, user["id"]))
    return {"ok": True}

# ---------- expenses ----------
class ExpenseIn(BaseModel):
    title: str
    amount: float
    category: str = "Other"
    kind: str = "expense"
    date: str
    note: str = ""

@api.get("/expenses")
def list_expenses(user=Depends(current_user)):
    return q("select * from expenses where user_id=? order by date desc, created_at desc", (user["id"],))

@api.post("/expenses")
def add_expense(b: ExpenseIn, user=Depends(current_user)):
    if b.amount <= 0:
        raise HTTPException(400, "Amount must be greater than 0")
    eid = str(uuid.uuid4())
    q("insert into expenses(id,user_id,title,amount,category,kind,date,note,created_at) values(?,?,?,?,?,?,?,?,?)",
      (eid, user["id"], b.title, b.amount, b.category, b.kind, b.date, b.note, now()))
    return q("select * from expenses where id=?", (eid,), one=True)

@api.delete("/expenses/{eid}")
def del_expense(eid: str, user=Depends(current_user)):
    q("delete from expenses where id=? and user_id=?", (eid, user["id"]))
    return {"ok": True}

# ---------- file helpers ----------
def result(filename, mime, data: bytes, **extra):
    return {"filename": filename, "mime": mime, "size": len(data), "data": base64.b64encode(data).decode(), **extra}

async def read_form(request: Request):
    form = await request.form()
    fields, files = {}, []
    for k, v in form.multi_items():
        if isinstance(v, UploadFile):
            files.append((v.filename or k, await v.read()))
        else:
            fields[k] = str(v)
    return fields, files

def open_pdf(data: bytes):
    try:
        return pymupdf.open(stream=data, filetype="pdf")
    except Exception:
        raise HTTPException(400, "That file is not a readable PDF")

def parse_pages(spec: str, total: int):
    idx = []
    for part in re.split(r"[,\s]+", spec.strip()):
        if not part:
            continue
        m = re.fullmatch(r"(\d+)(?:-(\d+))?", part)
        if not m:
            raise HTTPException(400, f"Bad page range: {part}")
        a, b = int(m[1]), int(m[2] or m[1])
        if a < 1 or b < a or b > total:
            raise HTTPException(400, f"Pages must be between 1 and {total}")
        idx += list(range(a - 1, b))
    if not idx:
        raise HTTPException(400, "Enter pages like 1-3,5")
    return idx

# ---------- PDF tools ----------
def _merge(files):
    out = pymupdf.open()
    for _, d in files:
        out.insert_pdf(open_pdf(d))
    return out.tobytes(garbage=3, deflate=True)

@api.post("/pdf/merge")
async def pdf_merge(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if len(files) < 2:
        raise HTTPException(400, "Pick at least 2 PDFs to merge")
    return result("merged.pdf", "application/pdf", await run_in_threadpool(_merge, files))

def _compress(data):
    doc = open_pdf(data)
    try:
        doc.rewrite_images(dpi_threshold=150, dpi_target=110, quality=55)
    except Exception:
        pass
    out = doc.tobytes(garbage=4, deflate=True, deflate_images=True, deflate_fonts=True, clean=True)
    return out if len(out) < len(data) else data

@api.post("/pdf/compress")
async def pdf_compress(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    data = files[0][1]
    out = await run_in_threadpool(_compress, data)
    return result("compressed.pdf", "application/pdf", out, original_size=len(data),
                  saved_percent=round(100 * (1 - len(out) / len(data)), 1))

def _split(data, spec):
    doc = open_pdf(data)
    doc.select(parse_pages(spec, doc.page_count))
    return doc.tobytes(garbage=3, deflate=True)

@api.post("/pdf/split")
async def pdf_split(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    out = await run_in_threadpool(_split, files[0][1], fields.get("pages", ""))
    return result("selected_pages.pdf", "application/pdf", out)

def _img2pdf(files):
    out = pymupdf.open()
    for name, d in files:
        try:
            im = Image.open(io.BytesIO(d)).convert("RGB")
        except Exception:
            raise HTTPException(400, f"{name} is not a supported image")
        buf = io.BytesIO(); im.save(buf, "JPEG", quality=90)
        img = pymupdf.open(stream=buf.getvalue(), filetype="jpeg")
        out.insert_pdf(pymupdf.open("pdf", img.convert_to_pdf()))
    return out.tobytes(deflate=True)

@api.post("/pdf/images-to-pdf")
async def images_to_pdf(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick at least one image")
    return result("images.pdf", "application/pdf", await run_in_threadpool(_img2pdf, files))

def pdf_text(data):
    return "\n\n".join(p.get_text() for p in open_pdf(data)).strip()

@api.post("/pdf/extract-text")
async def extract_text(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    text = await run_in_threadpool(pdf_text, files[0][1])
    if not text:
        raise HTTPException(400, "No selectable text found (it may be a scanned PDF)")
    return result("extracted.txt", "text/plain", text.encode(), text=text)

# ---------- translation (PDF text) ----------
@lru_cache(maxsize=1)
def text_langs() -> dict:
    """{'telugu': 'te', ...} from deep-translator's built-in table (no network needed)."""
    from deep_translator import GoogleTranslator
    return GoogleTranslator(source="auto", target="en").get_supported_languages(as_dict=True)

def resolve_lang(value: str) -> str:
    v = (value or "").strip().lower()
    table = text_langs()
    codes = {c.lower(): c for c in table.values()}
    if v in codes:
        return codes[v]
    if v in table:
        return table[v]
    raise HTTPException(400, "That language is not supported. Pick one from the list.")

def split_text(text: str, n: int = 4500):
    out, cur = [], ""
    for line in text.splitlines(keepends=True):
        while len(line) > n:
            if cur: out.append(cur); cur = ""
            out.append(line[:n]); line = line[n:]
        if len(cur) + len(line) > n:
            out.append(cur); cur = ""
        cur += line
    if cur: out.append(cur)
    return out

def translate_text(text: str, target: str) -> str:
    from deep_translator import GoogleTranslator
    tr = GoogleTranslator(source="auto", target=target)
    return "".join((tr.translate(c) or c) for c in split_text(text))

@api.get("/languages")
def languages(user=Depends(current_user)):
    try:
        items = [{"name": k.title(), "code": v} for k, v in text_langs().items()]
    except Exception:
        items = []
    return {"text": sorted(items, key=lambda x: x["name"])}

@api.post("/pdf/translate")
async def pdf_translate(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    target = resolve_lang(fields.get("language", ""))
    text = await run_in_threadpool(pdf_text, files[0][1])
    if not text:
        raise HTTPException(400, "No selectable text found (it may be a scanned PDF)")
    truncated = len(text) > MAX_TRANSLATE_CHARS
    try:
        out = await run_in_threadpool(translate_text, text[:MAX_TRANSLATE_CHARS], target)
    except Exception:
        raise HTTPException(502, "The translation service is busy. Please try again in a minute.")
    note = f"Only the first {MAX_TRANSLATE_CHARS:,} characters were translated." if truncated else None
    return result(f"translated_{target}.txt", "text/plain", out.encode(), text=out, note=note)

MAX_TYPED_CHARS = 10000

@api.post("/translate/text")
async def text_translate(request: Request, user=Depends(current_user)):
    fields, _ = await read_form(request)
    text = fields.get("text", "").strip()
    if not text:
        raise HTTPException(400, "Type or paste some text to translate")
    target = resolve_lang(fields.get("language", ""))
    truncated = len(text) > MAX_TYPED_CHARS
    try:
        out = await run_in_threadpool(translate_text, text[:MAX_TYPED_CHARS], target)
    except Exception:
        raise HTTPException(502, "The translation service is busy. Please try again in a minute.")
    note = f"Only the first {MAX_TYPED_CHARS:,} characters were translated." if truncated else None
    return result(f"translation_{target}.txt", "text/plain", out.encode(), text=out, note=note)

# ---------- QR ----------
def _qr(payload, logo=None):
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_H, box_size=12, border=3)
    qr.add_data(payload); qr.make(fit=True)
    img = qr.make_image(fill_color="#1F3F36", back_color="white").convert("RGB")
    if logo:
        lg = Image.open(io.BytesIO(logo)).convert("RGBA"); s = img.width // 4; lg.thumbnail((s, s))
        pad = Image.new("RGBA", (lg.width + 16, lg.height + 16), "white"); pad.paste(lg, (8, 8), lg)
        img.paste(pad, ((img.width - pad.width) // 2, (img.height - pad.height) // 2), pad)
    buf = io.BytesIO(); img.save(buf, "PNG")
    return buf.getvalue()

@api.post("/qr")
async def qr_generate(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    text = fields.get("text", "").strip()
    img = files[0][1] if files else None
    if not text and not img:
        raise HTTPException(400, "Type some text or pick an image")
    url = None
    if text:                       # text, or text + image (image becomes the centre logo)
        payload, logo = text, img
    else:                          # image only: host the image, QR points to it
        try:
            im = Image.open(io.BytesIO(img)).convert("RGB")
        except Exception:
            raise HTTPException(400, "Unsupported image")
        mid = uuid.uuid4().hex; im.save(MEDIA / f"{mid}.jpg", "JPEG", quality=88)
        proto = request.headers.get("x-forwarded-proto", "https")
        host = request.headers.get("x-forwarded-host") or request.headers.get("host")
        base = os.environ.get("PUBLIC_BASE_URL") or f"{proto}://{host}"
        url = payload = f"{base}/api/media/{mid}"; logo = None
    try:
        png = await run_in_threadpool(_qr, payload, logo)
    except Exception:
        raise HTTPException(400, "Could not build that QR code (text too long or bad image)")
    return result("qr_code.png", "image/png", png, url=url)

@api.get("/media/{mid}")
def media(mid: str):
    if not re.fullmatch(r"[0-9a-f]{32}", mid) or not (MEDIA / f"{mid}.jpg").exists():
        raise HTTPException(404, "Not found")
    return FileResponse(MEDIA / f"{mid}.jpg", media_type="image/jpeg")

# ---------- Video -> MP3 ----------
def _to_mp3(data, name):
    import imageio_ffmpeg
    ff = imageio_ffmpeg.get_ffmpeg_exe()
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, "in" + (Path(name).suffix or ".mp4")); dst = os.path.join(d, "out.mp3")
        with open(src, "wb") as f:
            f.write(data)
        p = subprocess.run([ff, "-y", "-i", src, "-vn", "-codec:a", "libmp3lame", "-b:a", "192k", dst],
                           capture_output=True, timeout=900)
        if p.returncode != 0 or not os.path.exists(dst):
            raise HTTPException(400, "Could not read audio from this video")
        with open(dst, "rb") as f:
            return f.read()

@api.post("/video/to-audio")
async def video_to_audio(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a video")
    name, data = files[0]
    out = await run_in_threadpool(_to_mp3, data, name)
    return result(f"{Path(name).stem or 'audio'}.mp3", "audio/mpeg", out)

# ---------- Audio studio (heavy AI work runs on the separate "audio engine") ----------
def engine_post(path, name, data, fields=None):
    import requests
    if not ENGINE_URL:
        raise HTTPException(503, "The audio engine is not connected yet. Ask the app owner to finish the audio setup.")
    try:
        r = requests.post(f"{ENGINE_URL}{path}", headers={"x-engine-key": ENGINE_KEY},
                          files={"file": (name, data)}, data=fields or {}, timeout=280)
    except requests.RequestException:
        raise HTTPException(503, "The audio engine is waking up. Please try again in a minute.")
    if r.status_code != 200:
        try: detail = r.json().get("detail")
        except Exception: detail = None
        raise HTTPException(r.status_code if r.status_code in (400, 413, 422) else 502, detail or "The audio engine had a problem.")
    return r.json()

@api.get("/audio/languages")
def audio_languages(user=Depends(current_user)):
    if not ENGINE_URL:
        return {"engine": False, "asr": [], "tts": []}
    import requests
    try:
        r = requests.get(f"{ENGINE_URL}/languages", headers={"x-engine-key": ENGINE_KEY}, timeout=60)
        return {"engine": True, **r.json()}
    except Exception:
        return {"engine": True, "asr": [], "tts": []}

@api.post("/audio/clean")
async def audio_clean(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick an audio clip")
    return await run_in_threadpool(engine_post, "/clean", files[0][0], files[0][1])

@api.post("/audio/translate")
async def audio_translate(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick an audio clip")
    return await run_in_threadpool(engine_post, "/translate", files[0][0], files[0][1], {"language": fields.get("language", "en")})

app = FastAPI(title="OmniTool")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
app.include_router(api)

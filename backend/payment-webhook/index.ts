// Supabase Edge Function: payment-webhook
// Paymob بيكلم الدالة دي لما العملية تخلص. بنتأكد إن الطلب جاي منهم فعلًا (HMAC)
// وبعدين نعلّم الطلب "مدفوع". لازم تقفل "Enforce JWT verification" للدالة دي بس.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const HMAC_SECRET = Deno.env.get("PAYMOB_HMAC_SECRET")!;

// الحقول اللي بيتحسب عليها التوقيع بالترتيب ده بالظبط (حسب توثيق Paymob)
const FIELDS = [
  "amount_cents", "created_at", "currency", "error_occured", "has_parent_transaction", "id",
  "integration_id", "is_3d_secure", "is_auth", "is_capture", "is_refunded", "is_standalone_payment",
  "is_voided", "order.id", "owner", "pending", "source_data.pan", "source_data.sub_type",
  "source_data.type", "success",
];
const get = (o: any, p: string) => p.split(".").reduce((a, k) => (a == null ? undefined : a[k]), o);
const str = (v: unknown) => (v === null || v === undefined ? "" : String(v));

async function hmacHex(key: string, msg: string) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(key), { name: "HMAC", hash: "SHA-512" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(msg));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

// ---- إشعار المتاجر بالإيميل (اختياري: بيشتغل لو RESEND_API_KEY و FROM_EMAIL متحطين) ----
const RESEND_API_KEY = Deno.env.get("RESEND_API_KEY");
const FROM_EMAIL = Deno.env.get("FROM_EMAIL");
const esc = (v: unknown) =>
  String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const SLOTS: Record<string, string> = { am: "صباحًا (9–12)", noon: "ظهرًا (12–4)", pm: "مساءً (4–9)" };

async function notifyStores(orderId: string) {
  if (!RESEND_API_KEY || !FROM_EMAIL) return;
  const { data: o } = await db.from("orders").select("code, deliver_date, slot").eq("id", orderId).maybeSingle();
  const { data: items } = await db.from("order_items")
    .select("name, options, price, store_id, stores(name, email)").eq("order_id", orderId);
  if (!o || !items) return;
  const by = new Map<string, { name: string; email: string; list: any[] }>();
  for (const i of items as any[]) {
    const email = i.stores?.email;
    if (!email) continue; // المتجر من غير إيميل: الأدمن هيتواصل معاه يدويًا
    const g = by.get(i.store_id) ?? { name: i.stores?.name ?? "", email, list: [] };
    g.list.push(i); by.set(i.store_id, g);
  }
  for (const g of by.values()) {
    const rows = g.list.map((i) => `<li>${esc(i.name)}${i.options ? " — " + esc(i.options) : ""} (${esc(i.price)} جنيه)</li>`).join("");
    const html = `<div dir="rtl" style="font-family:Tahoma,sans-serif"><h3>طلب جديد مدفوع من Gift Tech: #${esc(o.code)}</h3>
      <p>المنتجات المطلوبة من ${esc(g.name)}:</p><ul>${rows}</ul>
      <p>ميعاد تسليم العميل: ${esc(o.deliver_date)} ${esc(SLOTS[o.slot] ?? "")}. هنتواصل معاك لتحديد ميعاد الاستلام.</p></div>`;
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${RESEND_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM_EMAIL, to: g.email, subject: `طلب جديد #${o.code} من Gift Tech`, html }),
    });
    if (!res.ok) console.error("resend error", res.status, await res.text());
  }
}

Deno.serve(async (req) => {
  let payload: any;
  try { payload = await req.json(); } catch { return new Response("bad request", { status: 400 }); }
  const obj = payload?.obj;
  if (!obj) return new Response("ignored", { status: 200 });

  const given = (new URL(req.url).searchParams.get("hmac") ?? "").toLowerCase();
  const expected = await hmacHex(HMAC_SECRET, FIELDS.map((f) => str(get(obj, f))).join(""));
  if (!safeEqual(expected, given)) return new Response("invalid signature", { status: 401 });

  // نلاقي الطلب بالكود (special_reference) أو برقم عملية Paymob
  const code = str(get(obj, "order.merchant_order_id"));
  const paymobOrderId = str(get(obj, "order.id"));
  let order: any = null;
  if (code) ({ data: order } = await db.from("orders").select("id,total,payment_status").eq("code", code).maybeSingle());
  if (!order && paymobOrderId) ({ data: order } = await db.from("orders").select("id,total,payment_status").eq("payment_ref", paymobOrderId).maybeSingle());
  if (!order) return new Response("order not found", { status: 200 });

  const cents = Number(obj.amount_cents);
  if (obj.is_refunded === true || obj.is_voided === true) {
    await db.from("orders").update({ payment_status: "refunded" }).eq("id", order.id);
  } else if (obj.success === true && obj.pending !== true) {
    if (cents !== Math.round(Number(order.total) * 100)) {
      console.error("amount mismatch", order.id, cents, order.total);
      return new Response("amount mismatch", { status: 200 });
    }
    const { data: flipped } = await db.from("orders")
      .update({ payment_status: "paid", paid_at: new Date().toISOString(), payment_ref: paymobOrderId || undefined })
      .eq("id", order.id).neq("payment_status", "paid").select("id");
    // أول مرة بس يتعلّم فيها مدفوع: نبعت إيميل لكل متجر عنده منتجات في الطلب
    if (flipped && flipped.length) {
      try { await notifyStores(order.id); } catch (e) { console.error("notify stores failed", e); }
    }
  } else if (obj.success === false && obj.pending !== true && order.payment_status !== "paid") {
    await db.from("orders").update({ payment_status: "failed" }).eq("id", order.id);
  }
  return new Response("ok", { status: 200 });
});

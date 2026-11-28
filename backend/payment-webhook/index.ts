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
    await db.from("orders")
      .update({ payment_status: "paid", paid_at: new Date().toISOString(), payment_ref: paymobOrderId || undefined })
      .eq("id", order.id).neq("payment_status", "paid");
  } else if (obj.success === false && obj.pending !== true && order.payment_status !== "paid") {
    await db.from("orders").update({ payment_status: "failed" }).eq("id", order.id);
  }
  return new Response("ok", { status: 200 });
});

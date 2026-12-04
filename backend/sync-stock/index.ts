// Edge Function: مزامنة المخزون من موقع المتجر (Shopify / WooCommerce).
// ⚠️ جاهزة بس مش مفعّلة: بتشتغل بس على المتاجر اللي الأدمن حط لها integration + base_url + api_key في جدول store_integrations.
// المتاجر "manual" (بدون موقع) بتتعدل أرقامها يدويًا من بوابة المتجر ومبتتلمسش هنا.
// Schedule مقترح: كل 15 دقيقة.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

async function fetchStock(kind: string, base: string, key: string): Promise<Map<string, number>> {
  const m = new Map<string, number>();
  if (kind === "shopify") {
    // Admin REST API: GET /admin/api/2024-10/products.json  (X-Shopify-Access-Token)
    const r = await fetch(`${base}/admin/api/2024-10/products.json?limit=250`, { headers: { "X-Shopify-Access-Token": key } });
    if (!r.ok) throw new Error(`shopify ${r.status}`);
    for (const p of (await r.json()).products ?? []) for (const v of p.variants ?? []) m.set(String(v.id), v.inventory_quantity ?? 0);
  } else if (kind === "woocommerce") {
    // REST API: GET /wp-json/wc/v3/products  (key = "ck_xxx:cs_xxx")
    const r = await fetch(`${base}/wp-json/wc/v3/products?per_page=100`, { headers: { Authorization: "Basic " + btoa(key) } });
    if (!r.ok) throw new Error(`woo ${r.status}`);
    for (const p of await r.json()) if (p.manage_stock) m.set(String(p.id), p.stock_quantity ?? 0);
  }
  return m;
}

Deno.serve(async () => {
  const { data: list } = await db.from("store_integrations").select("store_id, base_url, api_key, stores!inner(integration)").neq("stores.integration", "manual");
  const out: Record<string, string> = {};
  for (const it of list ?? []) {
    try {
      if (!it.base_url || !it.api_key) throw new Error("missing credentials");
      const stock = await fetchStock((it as any).stores.integration, it.base_url, it.api_key);
      const { data: prods } = await db.from("products").select("id, external_id").eq("store_id", it.store_id).not("external_id", "is", null);
      for (const p of prods ?? []) if (stock.has(p.external_id!)) await db.from("products").update({ stock: stock.get(p.external_id!) }).eq("id", p.id);
      await db.from("store_integrations").update({ last_sync: new Date().toISOString(), last_error: null }).eq("store_id", it.store_id);
      out[it.store_id] = "ok";
    } catch (e) {
      await db.from("store_integrations").update({ last_error: String(e).slice(0, 300) }).eq("store_id", it.store_id);
      out[it.store_id] = String(e);
    }
  }
  return new Response(JSON.stringify(out), { headers: { "Content-Type": "application/json" } });
});

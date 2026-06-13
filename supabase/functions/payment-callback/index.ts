// =====================================================
// GAZLINK — Edge Function : payment-callback
// Reçoit la notification de Monetbil après paiement
// et met à jour le statut en base.
//
// Cette fonction est appelée par Monetbil (pas par l'app).
// URL à renseigner dans ton dashboard Monetbil :
//   https://<project>.supabase.co/functions/v1/payment-callback
// =====================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  // Supabase avec service_role pour bypasser RLS
  // (ce callback est appelé par Monetbil, pas par un utilisateur)
  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
  );

  try {
    // ── Parser le body (Monetbil envoie form-urlencoded ou JSON) ──
    let payload: Record<string, string> = {};

    const contentType = req.headers.get("content-type") ?? "";
    if (contentType.includes("application/json")) {
      payload = await req.json();
    } else {
      const text = await req.text();
      text.split("&").forEach((pair) => {
        const [k, v] = pair.split("=");
        if (k) payload[decodeURIComponent(k)] = decodeURIComponent(v ?? "");
      });
    }

    console.log("payment-callback payload:", JSON.stringify(payload));

    // ── Champs Monetbil attendus ───────────────────────────────
    // payment_ref   : référence unique du paiement
    // transaction_id: ID de transaction Monetbil
    // status        : "success" | "failed" | "cancelled"
    // amount        : montant en FCFA
    const {
      payment_ref,
      transaction_id,
      status: monetbilStatus,
      amount,
    } = payload;

    if (!payment_ref) {
      return new Response(
        JSON.stringify({ error: "payment_ref manquant" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Retrouver le paiement en base ─────────────────────────
    const { data: paiement, error: payError } = await supabase
      .from("paiements")
      .select("id, commande_id, montant, statut, client_id")
      .eq("reference_transaction", payment_ref)
      .single();

    if (payError || !paiement) {
      console.error("Paiement introuvable pour ref:", payment_ref);
      return new Response(
        JSON.stringify({ error: "Paiement introuvable" }),
        { status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Ignorer si déjà traité (idempotent)
    if (paiement.statut === "confirme" || paiement.statut === "rembourse") {
      console.log("Paiement déjà traité, ignoré:", payment_ref);
      return new Response(JSON.stringify({ success: true, info: "Déjà traité" }), {
        status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // ── Mapper le statut Monetbil → statut GazLink ────────────
    const nouveauStatut =
      monetbilStatus === "success"   ? "confirme"  :
      monetbilStatus === "failed"    ? "echoue"    :
      monetbilStatus === "cancelled" ? "echoue"    : "en_attente";

    // ── Mettre à jour le paiement ─────────────────────────────
    const { error: updatePayError } = await supabase
      .from("paiements")
      .update({
        statut:               nouveauStatut,
        reference_transaction: transaction_id ?? payment_ref,
        paid_at:              nouveauStatut === "confirme" ? new Date().toISOString() : null,
      })
      .eq("id", paiement.id);

    if (updatePayError) throw updatePayError;

    // ── Si paiement confirmé : mettre à jour la commande ──────
    if (nouveauStatut === "confirme") {

      // Passer la commande en "livree"
      const { error: cmdError } = await supabase
        .from("commandes")
        .update({
          statut:    "livree",
          livree_le: new Date().toISOString(),
        })
        .eq("id", paiement.commande_id);

      if (cmdError) {
        console.error("Erreur mise à jour commande:", cmdError);
      }

      // Log dans historique_actions
      await supabase.from("historique_actions").insert({
        utilisateur_id: paiement.client_id,
        action:         "paiement_confirme",
        details: {
          commande_id:    paiement.commande_id,
          paiement_id:    paiement.id,
          montant:        paiement.montant,
          payment_ref,
          transaction_id,
        },
      });

      console.log("Paiement confirmé pour commande:", paiement.commande_id);
    }

    // ── Si paiement échoué : log ───────────────────────────────
    if (nouveauStatut === "echoue") {
      await supabase.from("historique_actions").insert({
        utilisateur_id: paiement.client_id,
        action:         "paiement_echoue",
        details: {
          commande_id: paiement.commande_id,
          paiement_id: paiement.id,
          payment_ref,
          raison:      monetbilStatus,
        },
      });
    }

    return new Response(
      JSON.stringify({ success: true, statut: nouveauStatut }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );

  } catch (err) {
    console.error("payment-callback error:", err);
    return new Response(JSON.stringify({ error: "Erreur serveur interne" }), {
      status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});

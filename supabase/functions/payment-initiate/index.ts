// =====================================================
// GAZLINK — Edge Function : payment-initiate
// Initie un paiement Mobile Money (Orange / MTN)
// Structure prête pour Monetbil (ou autre agrégateur)
//
// POUR ACTIVER :
//   1. Créer un compte sur https://www.monetbil.com
//   2. Ajouter dans Supabase Dashboard > Settings > Edge Functions :
//      MONETBIL_SERVICE_KEY=votre_cle
//      MONETBIL_SERVICE_SECRET=votre_secret
//      GAZLINK_BASE_URL=https://votre-projet.supabase.co/functions/v1
// =====================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ── Structure Monetbil ────────────────────────────────
// Documentation : https://developers.monetbil.com
async function initierPaiementMonetbil(params: {
  montant:    number;
  telephone:  string;
  operateur:  "orange_money" | "mtn_money";
  commande_id: string;
  nom_client:  string;
}): Promise<{ success: boolean; payment_url?: string; payment_ref?: string; error?: string }> {

  const serviceKey    = Deno.env.get("MONETBIL_SERVICE_KEY");
  const serviceSecret = Deno.env.get("MONETBIL_SERVICE_SECRET");
  const baseUrl       = Deno.env.get("GAZLINK_BASE_URL");

  // ── Mode simulation (pas encore de credentials) ──
  if (!serviceKey || !serviceSecret) {
    console.warn("MONETBIL non configuré — mode simulation activé");
    return {
      success:     true,
      payment_ref: `SIM-${Date.now()}-${params.commande_id.slice(0, 8)}`,
      payment_url: `https://monetbil.com/pay/simulation?ref=SIM-${Date.now()}`,
    };
  }

  // ── Appel réel Monetbil ───────────────────────────
  const body = new URLSearchParams({
    service:          serviceKey,
    amount:           String(params.montant),
    phone:            params.telephone,
    country:          "CM",
    currency:         "XAF",
    item_ref:         params.commande_id,
    payment_ref:      `GAZLINK-${params.commande_id.slice(0, 8)}-${Date.now()}`,
    notify_url:       `${baseUrl}/payment-callback`,
    return_url:       `${baseUrl}/payment-callback`,
    logo:             "https://gazlink.cm/logo.png", // à remplacer par ton logo
    operator:         params.operateur === "orange_money" ? "CM_ORANGE" : "CM_MTN",
  });

  const response = await fetch("https://api.monetbil.com/payment/v1/placePayment", {
    method:  "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body,
  });

  const data = await response.json();

  if (data.success === 1 && data.payment_url) {
    return { success: true, payment_url: data.payment_url, payment_ref: data.payment_ref };
  }

  return { success: false, error: data.message ?? "Échec Monetbil" };
}

// ─────────────────────────────────────────────────────
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    // ── Auth ────────────────────────────────────────
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
      { global: { headers: { Authorization: req.headers.get("Authorization")! } } }
    );

    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError || !user) {
      return new Response(JSON.stringify({ error: "Non autorisé" }), {
        status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // ── Body ────────────────────────────────────────
    const { commande_id, moyen_paiement, telephone } = await req.json();

    if (!commande_id || !moyen_paiement || !telephone) {
      return new Response(
        JSON.stringify({ error: "commande_id, moyen_paiement et telephone sont requis" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (!["orange_money", "mtn_money", "especes"].includes(moyen_paiement)) {
      return new Response(
        JSON.stringify({ error: "moyen_paiement invalide" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Vérifier la commande ─────────────────────────
    const { data: commande, error: cmdError } = await supabase
      .from("commandes")
      .select("id, client_id, montant_a_payer_client, statut")
      .eq("id", commande_id)
      .eq("client_id", user.id)
      .single();

    if (cmdError || !commande) {
      return new Response(JSON.stringify({ error: "Commande introuvable" }), {
        status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (!["confirmee", "preparee", "en_livraison"].includes(commande.statut)) {
      return new Response(
        JSON.stringify({ error: `Impossible de payer une commande en statut "${commande.statut}"` }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Vérifier qu'un paiement confirmé n'existe pas déjà
    const { data: paiementExistant } = await supabase
      .from("paiements")
      .select("id, statut")
      .eq("commande_id", commande_id)
      .eq("statut", "confirme")
      .maybeSingle();

    if (paiementExistant) {
      return new Response(
        JSON.stringify({ error: "Cette commande est déjà payée" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Récupérer le profil client ───────────────────
    const { data: profil } = await supabase
      .from("profils")
      .select("nom")
      .eq("id", user.id)
      .single();

    // ── Paiement en espèces : enregistrement direct ──
    if (moyen_paiement === "especes") {
      const { data: paiement, error: payError } = await supabase
        .from("paiements")
        .insert({
          commande_id,
          client_id:             user.id,
          moyen_paiement:        "especes",
          telephone_transaction: telephone,
          montant:               commande.montant_a_payer_client,
          statut:                "en_attente", // confirmé par le livreur à la livraison
        })
        .select()
        .single();

      if (payError) throw payError;

      return new Response(
        JSON.stringify({ success: true, mode: "especes", paiement_id: paiement.id }),
        { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Mobile Money (Orange / MTN) ──────────────────
    const monetbilResult = await initierPaiementMonetbil({
      montant:     commande.montant_a_payer_client,
      telephone,
      operateur:   moyen_paiement as "orange_money" | "mtn_money",
      commande_id: commande.id,
      nom_client:  profil?.nom ?? "Client GazLink",
    });

    if (!monetbilResult.success) {
      return new Response(
        JSON.stringify({ error: monetbilResult.error ?? "Échec de l'initiation du paiement" }),
        { status: 502, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Enregistrer le paiement en attente
    const { data: paiement, error: payError } = await supabase
      .from("paiements")
      .insert({
        commande_id,
        client_id:              user.id,
        moyen_paiement,
        telephone_transaction:  telephone,
        reference_transaction:  monetbilResult.payment_ref,
        montant:                commande.montant_a_payer_client,
        statut:                 "en_attente",
      })
      .select()
      .single();

    if (payError) throw payError;

    return new Response(
      JSON.stringify({
        success:      true,
        paiement_id:  paiement.id,
        payment_url:  monetbilResult.payment_url,   // URL Monetbil à ouvrir dans l'app Flutter
        payment_ref:  monetbilResult.payment_ref,
        mode:         "simulation",                 // retiré quand MONETBIL_SERVICE_KEY est configuré
      }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );

  } catch (err) {
    console.error("payment-initiate error:", err);
    return new Response(JSON.stringify({ error: "Erreur serveur interne" }), {
      status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
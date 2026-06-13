-- =====================================================
-- GAZLINK — RLS POLICIES
-- Version : 1.0.0
-- Description : Sécurité complète par rôle sur toutes les tables
-- Rôles : client | livreur | gerant_depot | admin_global
-- =====================================================

-- =====================================================
-- HELPERS : fonctions réutilisables dans les policies
-- Évite les sous-requêtes répétées (meilleures perfs)
-- =====================================================

-- Retourne le rôle de l'utilisateur connecté
CREATE OR REPLACE FUNCTION auth_role()
RETURNS TEXT AS $$
    SELECT role FROM public.profils WHERE id = auth.uid() AND est_actif = true;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- Retourne le depot_id du gérant connecté
CREATE OR REPLACE FUNCTION auth_depot_id()
RETURNS UUID AS $$
    SELECT depot_id FROM public.profils WHERE id = auth.uid() AND est_actif = true;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- Retourne le livreur_id de l'utilisateur connecté
CREATE OR REPLACE FUNCTION auth_livreur_id()
RETURNS UUID AS $$
    SELECT id FROM public.livreurs WHERE profil_id = auth.uid();
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- =====================================================
-- ACTIVATION RLS
-- =====================================================
ALTER TABLE public.profils               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.depots                ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.livreurs              ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.types_bouteilles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tarifs_livraison      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_bouteilles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.adresses_clients      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commandes             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.livraisons            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paiements             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.alertes_stock         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.approvisionnements    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.historique_actions    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.campagne_subvention   ENABLE ROW LEVEL SECURITY;

-- =====================================================
-- SUPPRESSION DES ANCIENNES POLICIES (idempotent)
-- =====================================================
DO $$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT policyname, tablename FROM pg_policies WHERE schemaname = 'public'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', r.policyname, r.tablename);
    END LOOP;
END $$;

-- =====================================================
-- 1. PROFILS
-- =====================================================

-- SELECT : chacun voit son profil | gérant voit les livreurs de son dépôt | admin voit tout
CREATE POLICY "profils_select" ON public.profils FOR SELECT USING (
    auth.uid() = id
    OR auth_role() = 'admin_global'
    OR (
        auth_role() = 'gerant_depot'
        AND depot_id = auth_depot_id()
    )
);

-- INSERT : uniquement via l'inscription (service role) — les triggers Supabase Auth gèrent ça
CREATE POLICY "profils_insert" ON public.profils FOR INSERT WITH CHECK (
    auth.uid() = id
    OR auth_role() = 'admin_global'
);

-- UPDATE : chacun modifie son propre profil | admin modifie tout
CREATE POLICY "profils_update" ON public.profils FOR UPDATE USING (
    auth.uid() = id
    OR auth_role() = 'admin_global'
) WITH CHECK (
    auth.uid() = id
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit pour tout le monde (soft delete uniquement)
CREATE POLICY "profils_delete" ON public.profils FOR DELETE USING (false);

-- =====================================================
-- 2. DEPOTS
-- =====================================================

-- SELECT : tous les utilisateurs actifs voient les dépôts actifs
CREATE POLICY "depots_select" ON public.depots FOR SELECT USING (
    est_actif = true
    OR auth_role() = 'admin_global'
);

-- INSERT : admin uniquement
CREATE POLICY "depots_insert" ON public.depots FOR INSERT WITH CHECK (
    auth_role() = 'admin_global'
);

-- UPDATE : gérant modifie son propre dépôt | admin modifie tout
CREATE POLICY "depots_update" ON public.depots FOR UPDATE USING (
    id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit (soft delete via est_actif)
CREATE POLICY "depots_delete" ON public.depots FOR DELETE USING (false);

-- =====================================================
-- 3. LIVREURS
-- =====================================================

-- SELECT : livreur voit son propre profil | gérant voit ses livreurs | admin voit tout
CREATE POLICY "livreurs_select" ON public.livreurs FOR SELECT USING (
    profil_id = auth.uid()
    OR depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- INSERT : gérant crée des livreurs pour son dépôt | admin crée partout
CREATE POLICY "livreurs_insert" ON public.livreurs FOR INSERT WITH CHECK (
    (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

-- UPDATE : livreur met à jour sa disponibilité | gérant gère ses livreurs | admin gère tout
CREATE POLICY "livreurs_update" ON public.livreurs FOR UPDATE USING (
    profil_id = auth.uid()
    OR depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    profil_id = auth.uid()
    OR depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : gérant peut retirer un livreur de son dépôt | admin peut tout
CREATE POLICY "livreurs_delete" ON public.livreurs FOR DELETE USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- =====================================================
-- 4. TYPES_BOUTEILLES
-- =====================================================

-- SELECT : tout utilisateur actif voit les types actifs (pour passer commande)
CREATE POLICY "types_bouteilles_select" ON public.types_bouteilles FOR SELECT USING (
    (est_actif = true AND EXISTS (SELECT 1 FROM public.profils WHERE id = auth.uid() AND est_actif = true))
    OR auth_role() = 'admin_global'
);

-- INSERT : gérant crée les types de son dépôt | admin crée partout
CREATE POLICY "types_bouteilles_insert" ON public.types_bouteilles FOR INSERT WITH CHECK (
    (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

-- UPDATE : gérant modifie les types de son dépôt | admin modifie tout
CREATE POLICY "types_bouteilles_update" ON public.types_bouteilles FOR UPDATE USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit (soft delete via est_actif)
CREATE POLICY "types_bouteilles_delete" ON public.types_bouteilles FOR DELETE USING (false);

-- =====================================================
-- 5. TARIFS_LIVRAISON
-- =====================================================

-- SELECT : tout utilisateur actif (pour calculer les frais avant commande)
CREATE POLICY "tarifs_select" ON public.tarifs_livraison FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profils WHERE id = auth.uid() AND est_actif = true)
);

-- INSERT/UPDATE : gérant gère ses tarifs | admin gère tout
CREATE POLICY "tarifs_insert" ON public.tarifs_livraison FOR INSERT WITH CHECK (
    (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

CREATE POLICY "tarifs_update" ON public.tarifs_livraison FOR UPDATE USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : admin uniquement
CREATE POLICY "tarifs_delete" ON public.tarifs_livraison FOR DELETE USING (
    auth_role() = 'admin_global'
);

-- =====================================================
-- 6. STOCK_BOUTEILLES
-- =====================================================

-- SELECT : gérant voit le stock de son dépôt | admin voit tout
CREATE POLICY "stock_select" ON public.stock_bouteilles FOR SELECT USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- INSERT : gérant pour son dépôt | admin partout
CREATE POLICY "stock_insert" ON public.stock_bouteilles FOR INSERT WITH CHECK (
    (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

-- UPDATE : gérant pour son dépôt | admin partout | triggers système (SECURITY DEFINER)
CREATE POLICY "stock_update" ON public.stock_bouteilles FOR UPDATE USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit
CREATE POLICY "stock_delete" ON public.stock_bouteilles FOR DELETE USING (false);

-- =====================================================
-- 7. ADRESSES_CLIENTS
-- =====================================================

-- SELECT : client voit ses adresses | livreur voit l'adresse des commandes qui lui sont assignées | admin voit tout
CREATE POLICY "adresses_select" ON public.adresses_clients FOR SELECT USING (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
    OR (
        auth_role() = 'livreur'
        AND id IN (
            SELECT adresse_livraison_id FROM public.commandes c
            JOIN public.livraisons l ON l.commande_id = c.id
            WHERE l.livreur_id = auth_livreur_id()
        )
    )
);

-- INSERT : client gère ses propres adresses
CREATE POLICY "adresses_insert" ON public.adresses_clients FOR INSERT WITH CHECK (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
);

-- UPDATE : client modifie ses adresses | admin modifie tout
CREATE POLICY "adresses_update" ON public.adresses_clients FOR UPDATE USING (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
);

-- DELETE : client peut supprimer ses adresses (vraie suppression OK ici)
CREATE POLICY "adresses_delete" ON public.adresses_clients FOR DELETE USING (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
);

-- =====================================================
-- 8. COMMANDES
-- =====================================================

-- SELECT :
--   client → ses commandes
--   livreur → commandes qui lui sont assignées
--   gérant → commandes de son dépôt
--   admin → tout
CREATE POLICY "commandes_select" ON public.commandes FOR SELECT USING (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
    OR (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR (
        auth_role() = 'livreur'
        AND id IN (
            SELECT commande_id FROM public.livraisons
            WHERE livreur_id = auth_livreur_id()
        )
    )
);

-- INSERT : client crée ses commandes (le trigger calcule les montants)
CREATE POLICY "commandes_insert" ON public.commandes FOR INSERT WITH CHECK (
    client_id = auth.uid()
    AND EXISTS (SELECT 1 FROM public.profils WHERE id = auth.uid() AND est_actif = true)
);

-- UPDATE :
--   client peut annuler sa commande en_attente
--   gérant peut confirmer/préparer les commandes de son dépôt
--   admin peut tout modifier
CREATE POLICY "commandes_update" ON public.commandes FOR UPDATE USING (
    (client_id = auth.uid() AND statut = 'en_attente')
    OR (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
) WITH CHECK (
    (client_id = auth.uid() AND statut = 'en_attente')
    OR (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit (annulation via statut uniquement)
CREATE POLICY "commandes_delete" ON public.commandes FOR DELETE USING (false);

-- =====================================================
-- 9. LIVRAISONS
-- =====================================================

-- SELECT :
--   livreur → ses livraisons
--   client → livraison de ses commandes (pour le suivi GPS)
--   gérant → livraisons de son dépôt
--   admin → tout
CREATE POLICY "livraisons_select" ON public.livraisons FOR SELECT USING (
    livreur_id = auth_livreur_id()
    OR auth_role() = 'admin_global'
    OR (
        auth_role() = 'client'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE client_id = auth.uid()
        )
    )
    OR (
        auth_role() = 'gerant_depot'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE depot_id = auth_depot_id()
        )
    )
);

-- INSERT : gérant assigne une livraison | admin peut aussi
CREATE POLICY "livraisons_insert" ON public.livraisons FOR INSERT WITH CHECK (
    (
        auth_role() = 'gerant_depot'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE depot_id = auth_depot_id()
        )
    )
    OR auth_role() = 'admin_global'
);

-- UPDATE : livreur met à jour sa position et son statut | gérant gère les livraisons de son dépôt | admin tout
CREATE POLICY "livraisons_update" ON public.livraisons FOR UPDATE USING (
    livreur_id = auth_livreur_id()
    OR (
        auth_role() = 'gerant_depot'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE depot_id = auth_depot_id()
        )
    )
    OR auth_role() = 'admin_global'
) WITH CHECK (
    livreur_id = auth_livreur_id()
    OR (
        auth_role() = 'gerant_depot'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE depot_id = auth_depot_id()
        )
    )
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit
CREATE POLICY "livraisons_delete" ON public.livraisons FOR DELETE USING (false);

-- =====================================================
-- 10. PAIEMENTS
-- =====================================================

-- SELECT :
--   client → ses paiements
--   gérant → paiements des commandes de son dépôt
--   admin → tout
CREATE POLICY "paiements_select" ON public.paiements FOR SELECT USING (
    client_id = auth.uid()
    OR auth_role() = 'admin_global'
    OR (
        auth_role() = 'gerant_depot'
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE depot_id = auth_depot_id()
        )
    )
);

-- INSERT : client crée un paiement pour sa commande | admin peut aussi
CREATE POLICY "paiements_insert" ON public.paiements FOR INSERT WITH CHECK (
    (
        client_id = auth.uid()
        AND commande_id IN (
            SELECT id FROM public.commandes WHERE client_id = auth.uid()
        )
    )
    OR auth_role() = 'admin_global'
);

-- UPDATE : admin uniquement (confirmation des transactions Mobile Money)
CREATE POLICY "paiements_update" ON public.paiements FOR UPDATE USING (
    auth_role() = 'admin_global'
) WITH CHECK (
    auth_role() = 'admin_global'
);

-- DELETE : interdit
CREATE POLICY "paiements_delete" ON public.paiements FOR DELETE USING (false);

-- =====================================================
-- 11. ALERTES_STOCK
-- =====================================================

-- SELECT : gérant voit les alertes de son dépôt | admin voit tout
CREATE POLICY "alertes_select" ON public.alertes_stock FOR SELECT USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- INSERT : triggers SECURITY DEFINER uniquement (pas de policy INSERT manuelle)
CREATE POLICY "alertes_insert" ON public.alertes_stock FOR INSERT WITH CHECK (
    auth_role() = 'admin_global'
);

-- UPDATE : gérant résout les alertes de son dépôt | admin tout
CREATE POLICY "alertes_update" ON public.alertes_stock FOR UPDATE USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
) WITH CHECK (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- DELETE : interdit
CREATE POLICY "alertes_delete" ON public.alertes_stock FOR DELETE USING (false);

-- =====================================================
-- 12. APPROVISIONNEMENTS
-- =====================================================

-- SELECT : gérant voit les appros de son dépôt | admin voit tout
CREATE POLICY "appros_select" ON public.approvisionnements FOR SELECT USING (
    depot_id = auth_depot_id()
    OR auth_role() = 'admin_global'
);

-- INSERT : gérant approvisionne son dépôt | admin partout
CREATE POLICY "appros_insert" ON public.approvisionnements FOR INSERT WITH CHECK (
    (auth_role() = 'gerant_depot' AND depot_id = auth_depot_id())
    OR auth_role() = 'admin_global'
);

-- UPDATE/DELETE : admin uniquement (correction d'erreurs)
CREATE POLICY "appros_update" ON public.approvisionnements FOR UPDATE USING (
    auth_role() = 'admin_global'
) WITH CHECK (auth_role() = 'admin_global');

CREATE POLICY "appros_delete" ON public.approvisionnements FOR DELETE USING (
    auth_role() = 'admin_global'
);

-- =====================================================
-- 13. HISTORIQUE_ACTIONS
-- =====================================================

-- SELECT : chacun voit ses propres logs | gérant voit les logs de son dépôt | admin voit tout
CREATE POLICY "historique_select" ON public.historique_actions FOR SELECT USING (
    utilisateur_id = auth.uid()
    OR auth_role() = 'admin_global'
    OR (
        auth_role() = 'gerant_depot'
        AND details->>'depot_id' = auth_depot_id()::TEXT
    )
);

-- INSERT : triggers SECURITY DEFINER uniquement — personne n'écrit manuellement dans les logs
CREATE POLICY "historique_insert" ON public.historique_actions FOR INSERT WITH CHECK (false);

-- UPDATE/DELETE : interdit (les logs ne se modifient jamais)
CREATE POLICY "historique_update" ON public.historique_actions FOR UPDATE USING (false);
CREATE POLICY "historique_delete" ON public.historique_actions FOR DELETE USING (false);

-- =====================================================
-- 14. CAMPAGNE_SUBVENTION
-- =====================================================

-- SELECT : tout utilisateur actif peut lire la campagne (pour afficher le prix réduit)
CREATE POLICY "campagne_select" ON public.campagne_subvention FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profils WHERE id = auth.uid() AND est_actif = true)
);

-- INSERT/UPDATE/DELETE : admin uniquement
CREATE POLICY "campagne_insert" ON public.campagne_subvention FOR INSERT WITH CHECK (
    auth_role() = 'admin_global'
);

CREATE POLICY "campagne_update" ON public.campagne_subvention FOR UPDATE USING (
    auth_role() = 'admin_global'
) WITH CHECK (auth_role() = 'admin_global');

CREATE POLICY "campagne_delete" ON public.campagne_subvention FOR DELETE USING (
    auth_role() = 'admin_global'
);

-- =====================================================
-- TRIGGER : log automatique des actions importantes
-- =====================================================
CREATE OR REPLACE FUNCTION log_action(
    p_utilisateur_id UUID,
    p_action         TEXT,
    p_details        JSONB
)
RETURNS VOID AS $$
BEGIN
    INSERT INTO public.historique_actions (utilisateur_id, action, details)
    VALUES (p_utilisateur_id, p_action, p_details);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Log automatique à chaque nouvelle commande
CREATE OR REPLACE FUNCTION trg_log_commande()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM log_action(
        NEW.client_id,
        'commande_passee',
        jsonb_build_object(
            'commande_id',    NEW.id,
            'depot_id',       NEW.depot_id,
            'montant_client', NEW.montant_a_payer_client,
            'subvention',     NEW.subvention_appliquee,
            'priorite',       NEW.priorite,
            'statut',         NEW.statut
        )
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_log_nouvelle_commande
AFTER INSERT ON public.commandes
FOR EACH ROW EXECUTE FUNCTION trg_log_commande();

-- Log automatique quand le statut d'une commande change
CREATE OR REPLACE FUNCTION trg_log_statut_commande()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.statut <> NEW.statut THEN
        PERFORM log_action(
            auth.uid(),
            'statut_commande_change',
            jsonb_build_object(
                'commande_id', NEW.id,
                'depot_id',    NEW.depot_id,
                'ancien',      OLD.statut,
                'nouveau',     NEW.statut
            )
        );
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_log_statut_commande
AFTER UPDATE ON public.commandes
FOR EACH ROW EXECUTE FUNCTION trg_log_statut_commande();

-- Log automatique quand un approvisionnement est enregistré
CREATE OR REPLACE FUNCTION trg_log_appro()
RETURNS TRIGGER AS $$
BEGIN
    -- Mettre à jour le stock plein après approvisionnement
    INSERT INTO public.stock_bouteilles (depot_id, type_bouteille_id, quantite_pleine)
    VALUES (NEW.depot_id, NEW.type_bouteille_id, NEW.quantite_pleine)
    ON CONFLICT (depot_id, type_bouteille_id) DO UPDATE
        SET quantite_pleine = stock_bouteilles.quantite_pleine + NEW.quantite_pleine,
            last_updated    = now();

    -- Résoudre les alertes actives si stock reconstitué
    UPDATE public.alertes_stock
    SET est_resolue = true,
        resolue_le  = now()
    WHERE depot_id          = NEW.depot_id
      AND type_bouteille_id = NEW.type_bouteille_id
      AND est_resolue       = false;

    -- Logger
    PERFORM log_action(
        auth.uid(),
        'approvisionnement',
        jsonb_build_object(
            'depot_id',         NEW.depot_id,
            'type_bouteille_id', NEW.type_bouteille_id,
            'quantite',         NEW.quantite_pleine,
            'montant_total',    NEW.montant_total
        )
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_appro
AFTER INSERT ON public.approvisionnements
FOR EACH ROW EXECUTE FUNCTION trg_log_appro();
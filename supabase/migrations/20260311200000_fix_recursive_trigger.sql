-- Migration: Drop duplicate recursive trigger on leads
-- Date: 2026-03-11

-- Drop the excessively broad trg_auto_score_lead that causes infinite recursion
DROP TRIGGER IF EXISTS trg_auto_score_lead ON public.leads;

-- Also verify if we need to refine other triggers, but this is the main culprit for stack depth limit exceeded

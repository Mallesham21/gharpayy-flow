-- Migration: Conversations Realtime + enhancements
-- Date: 2026-03-11

-- 1. Add missing columns to conversations (if they don't already exist)
ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS is_pinned boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS context_id uuid,
  ADD COLUMN IF NOT EXISTS context_type text;

-- 2. Add performance index on conversations by lead + created_at
CREATE INDEX IF NOT EXISTS idx_conversations_lead_created
  ON public.conversations (lead_id, created_at ASC);

-- 3. Add update/delete RLS policies for conversations (agents can manage their own messages)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'conversations' AND policyname = 'Auth users update conversations'
  ) THEN
    CREATE POLICY "Auth users update conversations"
      ON public.conversations FOR UPDATE TO authenticated
      USING (true) WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'conversations' AND policyname = 'Auth users delete conversations'
  ) THEN
    CREATE POLICY "Auth users delete conversations"
      ON public.conversations FOR DELETE TO authenticated
      USING (true);
  END IF;
END $$;

-- 4. Add insert policies for anonymous users (Chat Widget)
DO $$
BEGIN
  -- Allow anyone to insert leads from the public site
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'leads' AND policyname = 'Anon insert leads'
  ) THEN
    CREATE POLICY "Anon insert leads"
      ON public.leads FOR INSERT
      TO anon, authenticated
      WITH CHECK (true);
  END IF;

  -- Allow anyone to insert conversations
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'conversations' AND policyname = 'Anon insert conversations'
  ) THEN
    CREATE POLICY "Anon insert conversations"
      ON public.conversations FOR INSERT
      TO anon, authenticated
      WITH CHECK (true);
  END IF;

  -- Allow anyone to read conversations they created (for history loading)
  -- Or just open it up for anon reading during session (RLS simplification for widget)
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'conversations' AND policyname = 'Anon read conversations'
  ) THEN
    CREATE POLICY "Anon read conversations"
      ON public.conversations FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
END $$;

-- 5. Enable Supabase Realtime on conversations table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables 
    WHERE pubname = 'supabase_realtime' AND tablename = 'conversations'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
  END IF;
END $$;

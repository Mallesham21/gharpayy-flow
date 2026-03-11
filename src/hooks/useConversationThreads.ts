import { useQuery, useMutation, useQueryClient } from '@tanstack/react-query';
import { useEffect } from 'react';
import { supabase } from '@/integrations/supabase/client';
import { toast } from 'sonner';

export interface ConversationThread {
  leadId: string;
  leadName: string;
  leadPhone: string;
  leadBudget?: string;
  leadLocation?: string;
  leadStatus?: string;
  lastMessage: string;
  lastMessageAt: string;
  channel: string;
  messageCount: number;
}

// ─── Thread list ──────────────────────────────────────────────────────────────
export const useConversationThreads = () =>
  useQuery({
    queryKey: ['conversation-threads'],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('conversations')
        .select('*, leads(id, name, phone, budget, preferred_location, status)')
        .order('created_at', { ascending: false });
      if (error) throw error;

      // Group by lead_id — latest message per lead becomes the preview
      const grouped: Record<string, ConversationThread> = {};
      for (const c of data || []) {
        const lid = c.lead_id;
        if (!grouped[lid]) {
          grouped[lid] = {
            leadId: lid,
            leadName: (c as any).leads?.name || 'Unknown',
            leadPhone: (c as any).leads?.phone || '',
            leadBudget: (c as any).leads?.budget || '',
            leadLocation: (c as any).leads?.preferred_location || '',
            leadStatus: (c as any).leads?.status || 'new',
            lastMessage: c.message,
            lastMessageAt: c.created_at,
            channel: c.channel,
            messageCount: 0,
          };
        }
        grouped[lid].messageCount++;
      }
      return Object.values(grouped).sort(
        (a, b) => new Date(b.lastMessageAt).getTime() - new Date(a.lastMessageAt).getTime()
      );
    },
  });

// ─── Per-lead messages with Realtime ─────────────────────────────────────────
export const useConversationMessages = (leadId: string | null) => {
  const qc = useQueryClient();

  // Subscribe to Realtime changes for this lead's conversation
  useEffect(() => {
    if (!leadId) return;

    const channel = supabase
      .channel(`conversations:lead:${leadId}`)
      .on(
        'postgres_changes',
        {
          event: 'INSERT',
          schema: 'public',
          table: 'conversations',
          filter: `lead_id=eq.${leadId}`,
        },
        (payload) => {
          // Append the new row instantly into the cached message list
          qc.setQueryData(['conversation-messages', leadId], (old: any[] | undefined) => {
            if (!old) return [payload.new];
            // Avoid duplicates (optimistic msg might already be there with temp id)
            const exists = old.some((m) => m.id === (payload.new as any).id);
            if (exists) return old;
            return [...old, payload.new];
          });
          // Also refresh the thread list preview
          qc.invalidateQueries({ queryKey: ['conversation-threads'] });
        }
      )
      .subscribe();

    return () => {
      supabase.removeChannel(channel);
    };
  }, [leadId, qc]);

  return useQuery({
    queryKey: ['conversation-messages', leadId],
    enabled: !!leadId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('conversations')
        .select('*, agents(id, name)')
        .eq('lead_id', leadId!)
        .order('created_at', { ascending: true });
      if (error) throw error;
      return data;
    },
  });
};

// ─── Send message with optimistic update ─────────────────────────────────────
export const useSendMessage = () => {
  const qc = useQueryClient();

  return useMutation({
    mutationFn: async (msg: {
      lead_id: string;
      message: string;
      channel?: string;
      agent_id?: string;
    }) => {
      const { data, error } = await supabase
        .from('conversations')
        .insert({
          lead_id: msg.lead_id,
          message: msg.message,
          direction: 'outbound',
          channel: msg.channel || 'whatsapp',
          agent_id: msg.agent_id || null,
        })
        .select()
        .single();
      if (error) throw error;
      return data;
    },

    // Optimistic update — message appears instantly before server confirms
    onMutate: async (msg) => {
      await qc.cancelQueries({ queryKey: ['conversation-messages', msg.lead_id] });
      const previous = qc.getQueryData(['conversation-messages', msg.lead_id]);

      const optimisticMsg = {
        id: `optimistic-${Date.now()}`,
        lead_id: msg.lead_id,
        message: msg.message,
        direction: 'outbound',
        channel: msg.channel || 'whatsapp',
        agent_id: msg.agent_id || null,
        created_at: new Date().toISOString(),
        is_pinned: false,
        context_id: null,
        context_type: null,
        agents: null,
      };

      qc.setQueryData(['conversation-messages', msg.lead_id], (old: any[] | undefined) =>
        old ? [...old, optimisticMsg] : [optimisticMsg]
      );

      return { previous };
    },

    // If server fails, roll back the optimistic message
    onError: (err: any, msg, context: any) => {
      if (context?.previous) {
        qc.setQueryData(['conversation-messages', msg.lead_id], context.previous);
      }
      toast.error(err?.message || 'Failed to send message. Please try again.');
    },

    // Replace optimistic msg with the real one from server
    onSuccess: (data, msg) => {
      qc.setQueryData(['conversation-messages', msg.lead_id], (old: any[] | undefined) => {
        if (!old) return [data];
        // Remove the optimistic placeholder and add real data
        return old.filter((m) => !m.id.startsWith('optimistic-')).concat(data);
      });
      qc.invalidateQueries({ queryKey: ['conversation-threads'] });
    },
  });
};

// ─── Message templates ────────────────────────────────────────────────────────
export const useMessageTemplates = () =>
  useQuery({
    queryKey: ['message-templates'],
    queryFn: async () => {
      const { data, error } = await supabase.from('message_templates').select('*').order('name');
      if (error) throw error;
      return data;
    },
  });

// ─── Inbound message simulation (for testing / future webhook integration) ───
export const useSimulateInboundMessage = () => {
  const qc = useQueryClient();

  return useMutation({
    mutationFn: async (msg: { lead_id: string; message: string; channel?: string }) => {
      const { data, error } = await supabase
        .from('conversations')
        .insert({
          lead_id: msg.lead_id,
          message: msg.message,
          direction: 'inbound',
          channel: msg.channel || 'whatsapp',
        })
        .select()
        .single();
      if (error) throw error;
      return data;
    },
    onSuccess: (_, msg) => {
      qc.invalidateQueries({ queryKey: ['conversation-messages', msg.lead_id] });
      qc.invalidateQueries({ queryKey: ['conversation-threads'] });
    },
    onError: (err: any) => {
      toast.error(err?.message || 'Failed to simulate inbound message.');
    },
  });
};

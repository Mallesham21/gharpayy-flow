import { useState, useRef, useEffect } from 'react';
import { X, Send, Bot, User, Loader2, MessageCircle } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { motion, AnimatePresence } from 'framer-motion';
import { supabase } from '@/integrations/supabase/client';
import { toast } from 'sonner';

interface ChatMessage {
  id: string;
  role: 'user' | 'bot' | 'agent';
  text: string;
  time: string;
  persisted?: boolean;
}

const FAQ_RESPONSES: Record<string, string> = {
  food: 'Most of our PGs offer home-cooked meals (breakfast + dinner) included in the rent. Some properties offer meal plans as add-ons. Check the amenities section for details!',
  rent: 'Rent varies by room type and sharing. You can see exact per-bed pricing in the "Available Rooms" section. All prices are inclusive of maintenance charges.',
  wifi: 'Yes! All our verified PGs come with high-speed WiFi (minimum 50 Mbps). This is included in your monthly rent.',
  deposit: 'Security deposit is typically 1-2 months rent, refundable at move-out. The exact amount will be shared during booking confirmation.',
  'move-in': 'You can move in as early as 24 hours after booking confirmation! Just select your preferred move-in date during the pre-booking process.',
  laundry: 'Laundry services vary by property. Most PGs have washing machines available, and some offer professional laundry service at an extra charge.',
  security: 'All Gharpayy verified PGs have 24/7 security with CCTV surveillance, biometric/key card access, and security guards.',
  cleaning: 'Room cleaning is provided 2-3 times per week at most properties. Common areas are cleaned daily.',
  rules: 'Most PGs have standard house rules around visitor timings and noise levels. Each property page lists specific rules. We recommend checking before booking.',
  available: 'You can see real-time bed availability in the "Available Rooms" section above. Green beds are available for instant booking!',
};

const getAutoResponse = (message: string): string | null => {
  const lower = message.toLowerCase();
  for (const [key, response] of Object.entries(FAQ_RESPONSES)) {
    if (lower.includes(key)) return response;
  }
  if (lower.includes('price') || lower.includes('cost') || lower.includes('charge')) return FAQ_RESPONSES.rent;
  if (lower.includes('internet') || lower.includes('broadband')) return FAQ_RESPONSES.wifi;
  if (lower.includes('safe') || lower.includes('guard')) return FAQ_RESPONSES.security;
  return null;
};

interface PropertyChatProps {
  propertyName: string;
  propertyId?: string;
  isOpen: boolean;
  onClose: () => void;
  /** Optional: pass a known leadId to skip the capture step */
  leadId?: string | null;
}

export default function PropertyChat({ propertyName, propertyId, isOpen, onClose, leadId: externalLeadId }: PropertyChatProps) {
  // ─── State ────────────────────────────────────────────────────────────────
  // 'capture' = asking for name+phone before first message
  // 'chatting' = actively messaging
  const [phase, setPhase] = useState<'capture' | 'chatting'>('capture');

  const [captureForm, setCaptureForm] = useState({ name: '', phone: '' });
  const [captureError, setCaptureError] = useState('');
  const [captureLoading, setCaptureLoading] = useState(false);

  const [leadId, setLeadId] = useState<string | null>(externalLeadId || null);

  const [messages, setMessages] = useState<ChatMessage[]>([
    {
      id: 'welcome',
      role: 'bot',
      text: `Hi! 👋 I'm here to help you with **${propertyName}**. What's your name and phone number so we can assist you better?`,
      time: new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }),
      persisted: true,
    },
  ]);

  const [input, setInput] = useState('');
  const [isTyping, setIsTyping] = useState(false);
  const [isSaving, setIsSaving] = useState(false);
  const scrollRef = useRef<HTMLDivElement>(null);

  // If external leadId is provided, skip capture phase
  useEffect(() => {
    if (externalLeadId) {
      setLeadId(externalLeadId);
      setPhase('chatting');
      setMessages([{
        id: 'welcome',
        role: 'bot',
        text: `Hi! 👋 I'm here to help you with ${propertyName}. Ask me about rent, food, amenities, move-in process, or anything else!`,
        time: new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }),
        persisted: true,
      }]);
    }
  }, [externalLeadId, propertyName]);

  // Auto-scroll on new messages
  useEffect(() => {
    scrollRef.current?.scrollTo({ top: scrollRef.current.scrollHeight, behavior: 'smooth' });
  }, [messages, isTyping]);

  // ─── Step 1: Create or reuse a lead ──────────────────────────────────────
  const handleCapture = async () => {
    const name = captureForm.name.trim();
    const phone = captureForm.phone.trim();

    if (!name) { setCaptureError('Please enter your name'); return; }
    if (!phone || phone.length < 7) { setCaptureError('Please enter a valid phone number'); return; }

    setCaptureError('');
    setCaptureLoading(true);

    try {
      // Check if a lead with this phone already exists
      const { data: existing, error: fetchError } = await supabase
        .from('leads')
        .select('id')
        .eq('phone', phone)
        .maybeSingle();

      if (fetchError) throw fetchError;

      let resolvedLeadId: string;

      if (existing?.id) {
        // Reuse existing lead — don't create duplicates
        resolvedLeadId = existing.id;
      } else {
        // Create a new lead from the chat widget
        const { data: newLead, error: insertError } = await supabase
          .from('leads')
          .insert({
            name,
            phone,
            source: 'website',
            status: 'new',
            property_id: propertyId || null,
            preferred_location: propertyName,
            notes: `Lead captured via Chat Widget on property: ${propertyName}`,
          })
          .select('id')
          .single();

        if (insertError) throw insertError;
        resolvedLeadId = newLead.id;
      }

      setLeadId(resolvedLeadId);

      // Move to chatting phase
      setPhase('chatting');
      setMessages([
        {
          id: 'welcome-chat',
          role: 'bot',
          text: `Nice to meet you, ${name}! 😊 Ask me anything about ${propertyName} — rent, food, WiFi, move-in, or anything else!`,
          time: new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }),
          persisted: true,
        },
      ]);
    } catch (err) {
      console.error('Lead creation error:', err);
      setCaptureError(err instanceof Error ? err.message : 'Something went wrong. Please try again.');
    } finally {
      setCaptureLoading(false);
    }
  };

  // ─── Step 2: Persist a message to Supabase ────────────────────────────────
  const persistMessage = async (message: string, direction: 'inbound' | 'outbound', currentLeadId: string) => {
    const { error } = await supabase.from('conversations').insert({
      lead_id: currentLeadId,
      message,
      direction,
      channel: 'chat_widget',
    });
    if (error) {
      console.error('Failed to persist message:', error);
      throw error;
    }
  };

  // ─── Step 3: Send message ─────────────────────────────────────────────────
  const sendMessage = async (text: string) => {
    if (!text.trim() || isSaving || !leadId) return;

    const now = new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    const msgId = `user-${Date.now()}`;

    // Optimistic: add user message to UI immediately
    const userMsg: ChatMessage = {
      id: msgId,
      role: 'user',
      text: text.trim(),
      time: now,
      persisted: false,
    };
    setMessages(prev => [...prev, userMsg]);
    setInput('');
    setIsSaving(true);
    setIsTyping(true);

    // Persist customer message
    try {
      await persistMessage(text.trim(), 'inbound', leadId);
      setMessages(prev => prev.map(m => m.id === msgId ? { ...m, persisted: true } : m));
    } catch {
      toast.error('Message could not be saved. Please check your connection.');
    } finally {
      setIsSaving(false);
    }

    // Bot/agent reply
    setTimeout(async () => {
      const auto = getAutoResponse(text);
      const botReply = auto ||
        "Thanks for your question! I'm connecting you with a Gharpayy housing advisor who can help. They usually respond within 2 minutes. You'll also get a WhatsApp message shortly.";

      const botId = `bot-${Date.now()}`;
      const botMsg: ChatMessage = {
        id: botId,
        role: auto ? 'bot' : 'agent',
        text: botReply,
        time: new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }),
        persisted: false,
      };

      setMessages(prev => [...prev, botMsg]);
      setIsTyping(false);

      // Persist bot reply
      try {
        await persistMessage(botReply, 'outbound', leadId);
        setMessages(prev => prev.map(m => m.id === botId ? { ...m, persisted: true } : m));
      } catch {
        // non-blocking — reply already shown to user
      }
    }, 800 + Math.random() * 600);
  };

  const quickQuestions = ['What about food?', 'Is WiFi included?', 'Security details?', 'Move-in process?'];

  return (
    <AnimatePresence>
      {isOpen && (
        <motion.div
          initial={{ opacity: 0, y: 20, scale: 0.95 }}
          animate={{ opacity: 1, y: 0, scale: 1 }}
          exit={{ opacity: 0, y: 20, scale: 0.95 }}
          className="fixed bottom-4 right-4 z-50 w-[380px] max-w-[calc(100vw-2rem)] bg-card border border-border rounded-2xl shadow-xl flex flex-col overflow-hidden"
          style={{ height: phase === 'capture' ? 'auto' : 520 }}
        >
          {/* ── Header ── */}
          <div className="flex items-center justify-between px-4 py-3 border-b border-border bg-secondary/30 shrink-0">
            <div className="flex items-center gap-2">
              <div className="w-8 h-8 rounded-full bg-accent flex items-center justify-center">
                <span className="text-accent-foreground font-bold text-xs">G</span>
              </div>
              <div>
                <p className="text-sm font-semibold text-foreground">Gharpayy Support</p>
                <p className="text-[10px] text-success flex items-center gap-1">
                  <span className="w-1.5 h-1.5 rounded-full bg-success inline-block" /> Online
                </p>
              </div>
            </div>
            <div className="flex items-center gap-1.5">
              {isSaving && <Loader2 size={12} className="animate-spin text-muted-foreground" />}
              <button onClick={onClose} className="p-1.5 rounded-lg hover:bg-muted transition-colors">
                <X size={16} className="text-muted-foreground" />
              </button>
            </div>
          </div>

          {/* ── PHASE: Capture name + phone ── */}
          {phase === 'capture' && (
            <div className="p-5 space-y-4">
              <div className="flex items-start gap-2">
                <div className="w-6 h-6 rounded-full bg-accent/10 flex items-center justify-center shrink-0 mt-0.5">
                  <Bot size={12} className="text-accent" />
                </div>
                <div className="px-3 py-2 rounded-xl bg-secondary text-[13px] leading-relaxed rounded-bl-md text-foreground">
                  Hi! 👋 I'm here to help you with <strong>{propertyName}</strong>.<br />
                  <span className="text-muted-foreground">Please share your details so we can assist you:</span>
                </div>
              </div>

              <div className="space-y-2.5">
                <div>
                  <label className="text-[11px] text-muted-foreground mb-1 block">Your Name *</label>
                  <Input
                    placeholder="e.g. Rahul Sharma"
                    value={captureForm.name}
                    onChange={e => setCaptureForm(f => ({ ...f, name: e.target.value }))}
                    onKeyDown={e => e.key === 'Enter' && handleCapture()}
                    className="h-9 text-sm"
                    autoFocus
                  />
                </div>
                <div>
                  <label className="text-[11px] text-muted-foreground mb-1 block">Phone Number *</label>
                  <Input
                    placeholder="e.g. 9876543210"
                    value={captureForm.phone}
                    onChange={e => setCaptureForm(f => ({ ...f, phone: e.target.value }))}
                    onKeyDown={e => e.key === 'Enter' && handleCapture()}
                    className="h-9 text-sm"
                    type="tel"
                  />
                </div>
                {captureError && (
                  <p className="text-[11px] text-destructive">{captureError}</p>
                )}
                <Button
                  className="w-full h-9 gap-2 bg-accent hover:bg-accent/90 text-accent-foreground text-sm"
                  onClick={handleCapture}
                  disabled={captureLoading}
                >
                  {captureLoading
                    ? <><Loader2 size={14} className="animate-spin" /> Starting chat...</>
                    : <><MessageCircle size={14} /> Start Chat</>}
                </Button>
                <p className="text-[10px] text-muted-foreground text-center">
                  Your info is only used to assist you. We respect your privacy.
                </p>
              </div>
            </div>
          )}

          {/* ── PHASE: Active chat ── */}
          {phase === 'chatting' && (
            <>
              {/* Messages */}
              <div ref={scrollRef} className="flex-1 overflow-y-auto px-4 py-3 space-y-3">
                {messages.map(msg => (
                  <div key={msg.id} className={`flex ${msg.role === 'user' ? 'justify-end' : 'justify-start'}`}>
                    <div className={`max-w-[85%] ${msg.role === 'user' ? '' : 'flex gap-2'}`}>
                      {msg.role !== 'user' && (
                        <div className={`w-6 h-6 rounded-full flex items-center justify-center shrink-0 mt-0.5 ${msg.role === 'bot' ? 'bg-accent/10' : 'bg-info/10'}`}>
                          {msg.role === 'bot' ? <Bot size={12} className="text-accent" /> : <User size={12} className="text-info" />}
                        </div>
                      )}
                      <div>
                        <div className={`px-3 py-2 rounded-xl text-[13px] leading-relaxed ${
                          msg.role === 'user'
                            ? 'bg-accent text-accent-foreground rounded-br-md'
                            : 'bg-secondary text-foreground rounded-bl-md'
                        } ${!msg.persisted && msg.role === 'user' ? 'opacity-70' : ''}`}>
                          {msg.text}
                        </div>
                        <div className="flex items-center gap-1 mt-0.5 px-1">
                          <p className="text-[9px] text-muted-foreground">{msg.time}</p>
                          {!msg.persisted && msg.role === 'user' && (
                            <Loader2 size={8} className="animate-spin text-muted-foreground" />
                          )}
                          {msg.persisted && msg.role === 'user' && (
                            <span className="text-[8px] text-muted-foreground">✓</span>
                          )}
                        </div>
                      </div>
                    </div>
                  </div>
                ))}

                {/* Typing indicator */}
                {isTyping && (
                  <div className="flex items-center gap-2">
                    <div className="w-6 h-6 rounded-full bg-accent/10 flex items-center justify-center">
                      <Bot size={12} className="text-accent" />
                    </div>
                    <div className="px-3 py-2 rounded-xl bg-secondary flex items-center gap-1">
                      <span className="w-1.5 h-1.5 rounded-full bg-muted-foreground/50 animate-bounce" style={{ animationDelay: '0ms' }} />
                      <span className="w-1.5 h-1.5 rounded-full bg-muted-foreground/50 animate-bounce" style={{ animationDelay: '150ms' }} />
                      <span className="w-1.5 h-1.5 rounded-full bg-muted-foreground/50 animate-bounce" style={{ animationDelay: '300ms' }} />
                    </div>
                  </div>
                )}
              </div>

              {/* Quick questions (shown only when few messages) */}
              {messages.length <= 2 && (
                <div className="px-4 pb-2 flex gap-1.5 flex-wrap shrink-0">
                  {quickQuestions.map(q => (
                    <button
                      key={q}
                      onClick={() => sendMessage(q)}
                      className="text-[11px] px-2.5 py-1 rounded-full bg-secondary text-secondary-foreground hover:bg-muted transition-colors"
                    >
                      {q}
                    </button>
                  ))}
                </div>
              )}

              {/* Input bar */}
              <div className="px-3 py-2.5 border-t border-border flex gap-2 shrink-0">
                <Input
                  value={input}
                  onChange={e => setInput(e.target.value)}
                  onKeyDown={e => e.key === 'Enter' && sendMessage(input)}
                  placeholder="Ask about this PG..."
                  className="h-9 text-sm"
                  disabled={isSaving}
                />
                <Button
                  size="sm"
                  className="h-9 w-9 p-0 bg-accent hover:bg-accent/90 shrink-0"
                  onClick={() => sendMessage(input)}
                  disabled={!input.trim() || isSaving}
                >
                  {isSaving
                    ? <Loader2 size={14} className="text-accent-foreground animate-spin" />
                    : <Send size={14} className="text-accent-foreground" />}
                </Button>
              </div>
            </>
          )}
        </motion.div>
      )}
    </AnimatePresence>
  );
}

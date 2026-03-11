import { useState } from 'react';
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogTrigger } from '@/components/ui/dialog';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Textarea } from '@/components/ui/textarea';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select';
import { Plus } from 'lucide-react';
import { useCreateVisit, useLeads, useProperties, useAgents } from '@/hooks/useCrmData';
import type { VisitInsert } from '@/hooks/useCrmData';
import { toast } from 'sonner';

interface FormState {
  lead_id: string;
  property_id: string;
  assigned_staff_id: string;
  scheduled_at: string;
  notes: string;
}

const INITIAL_FORM: FormState = {
  lead_id: '',
  property_id: '',
  assigned_staff_id: '',
  scheduled_at: '',
  notes: '',
};

const AddVisitDialog = () => {
  const [open, setOpen] = useState(false);
  const [form, setForm] = useState<FormState>(INITIAL_FORM);

  const createVisit = useCreateVisit();
  const { data: leads } = useLeads();
  const { data: properties } = useProperties();
  const { data: agents } = useAgents();

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();

    if (!form.lead_id || !form.property_id || !form.scheduled_at) {
      toast.error('Lead, property, and date/time are required');
      return;
    }

    // Build a correctly typed insert payload
    const payload: VisitInsert = {
      lead_id: form.lead_id,
      property_id: form.property_id,
      // Empty string must become null — Postgres FK cannot accept ''
      assigned_staff_id: form.assigned_staff_id.trim() || null,
      scheduled_at: new Date(form.scheduled_at).toISOString(),
      notes: form.notes.trim() || null,
      // outcome is null initially — visit is simply "scheduled"
      outcome: null,
    };

    try {
      await createVisit.mutateAsync(payload);
      toast.success('Visit scheduled successfully!');
      setOpen(false);
      setForm(INITIAL_FORM);
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Failed to schedule visit';
      toast.error(message);
    }
  };

  const handleOpenChange = (nextOpen: boolean) => {
    setOpen(nextOpen);
    // Reset form when dialog closes without submitting
    if (!nextOpen) setForm(INITIAL_FORM);
  };

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogTrigger asChild>
        <Button size="sm" className="gap-1.5 text-xs">
          <Plus size={13} /> Schedule Visit
        </Button>
      </DialogTrigger>

      <DialogContent className="sm:max-w-[460px]">
        <DialogHeader>
          <DialogTitle className="font-display">Schedule a Visit</DialogTitle>
        </DialogHeader>

        <form onSubmit={handleSubmit} className="space-y-4 mt-2">
          {/* Lead */}
          <div className="space-y-1.5">
            <Label className="text-xs">Lead *</Label>
            <Select
              value={form.lead_id}
              onValueChange={v => setForm(f => ({ ...f, lead_id: v }))}
            >
              <SelectTrigger>
                <SelectValue placeholder="Select lead" />
              </SelectTrigger>
              <SelectContent>
                {leads?.map(l => (
                  <SelectItem key={l.id} value={l.id}>
                    {l.name} — {l.phone}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          {/* Property */}
          <div className="space-y-1.5">
            <Label className="text-xs">Property *</Label>
            <Select
              value={form.property_id}
              onValueChange={v => setForm(f => ({ ...f, property_id: v }))}
            >
              <SelectTrigger>
                <SelectValue placeholder="Select property" />
              </SelectTrigger>
              <SelectContent>
                {properties?.map(p => (
                  <SelectItem key={p.id} value={p.id}>
                    {p.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          {/* Assign Staff (optional) */}
          <div className="space-y-1.5">
            <Label className="text-xs">Assign Staff (optional)</Label>
            <Select
              value={form.assigned_staff_id}
              onValueChange={v => setForm(f => ({ ...f, assigned_staff_id: v }))}
            >
              <SelectTrigger>
                <SelectValue placeholder="Select staff member" />
              </SelectTrigger>
              <SelectContent>
                {agents?.map(a => (
                  <SelectItem key={a.id} value={a.id}>
                    {a.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          {/* Date & Time */}
          <div className="space-y-1.5">
            <Label className="text-xs">Date &amp; Time *</Label>
            <Input
              type="datetime-local"
              value={form.scheduled_at}
              onChange={e => setForm(f => ({ ...f, scheduled_at: e.target.value }))}
            />
          </div>

          {/* Notes (optional) */}
          <div className="space-y-1.5">
            <Label className="text-xs">Notes (optional)</Label>
            <Textarea
              placeholder="Any special instructions or visit details…"
              className="resize-none text-xs h-20"
              value={form.notes}
              onChange={e => setForm(f => ({ ...f, notes: e.target.value }))}
            />
          </div>

          {/* Actions */}
          <div className="flex justify-end gap-2 pt-2">
            <Button
              type="button"
              variant="outline"
              size="sm"
              onClick={() => handleOpenChange(false)}
            >
              Cancel
            </Button>
            <Button
              type="submit"
              size="sm"
              disabled={createVisit.isPending}
            >
              {createVisit.isPending ? 'Scheduling…' : 'Schedule Visit'}
            </Button>
          </div>
        </form>
      </DialogContent>
    </Dialog>
  );
};

export default AddVisitDialog;

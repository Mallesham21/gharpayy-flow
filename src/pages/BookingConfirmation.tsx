import { useNavigate } from 'react-router-dom';
import { Button } from '@/components/ui/button';
import { Card, CardContent } from '@/components/ui/card';
import { CheckCircle2, ChevronRight } from 'lucide-react';
import { motion } from 'framer-motion';

export default function BookingConfirmation() {
  const navigate = useNavigate();

  return (
    <div className="min-h-screen bg-background flex flex-col items-center justify-center p-4">
      <motion.div
        initial={{ scale: 0.9, opacity: 0 }}
        animate={{ scale: 1, opacity: 1 }}
        transition={{ duration: 0.4 }}
        className="w-full max-w-md"
      >
        <Card className="border-success/20 shadow-lg">
          <CardContent className="pt-10 pb-8 px-8 text-center flex flex-col items-center">
            <div className="h-20 w-20 bg-success/10 rounded-full flex items-center justify-center mb-6">
              <CheckCircle2 size={40} className="text-success" />
            </div>
            
            <h1 className="text-2xl font-bold tracking-tight mb-2">Booking Confirmed!</h1>
            <p className="text-muted-foreground text-sm mb-8">
              Your payment was successful and your bed has been successfully booked. 
              Our team will contact you shortly with move-in instructions.
            </p>
            
            <div className="w-full space-y-3">
              <Button 
                onClick={() => navigate('/explore')} 
                className="w-full bg-accent hover:bg-accent/90 text-accent-foreground"
              >
                Explore More Properties
              </Button>
              <Button 
                variant="outline" 
                onClick={() => navigate('/')} 
                className="w-full"
              >
                Back to Home <ChevronRight size={16} className="ml-1" />
              </Button>
            </div>
          </CardContent>
        </Card>
      </motion.div>
    </div>
  );
}

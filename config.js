// Configuração do backend (Supabase → Project Settings → API).
// • Vazio  → a Praça roda em MODO DEMO (dados só no navegador, personagens fictícios).
// • Preenchido → MODO NUVEM: contas reais, dados compartilhados e ao vivo.
// A chave "anon"/"publishable" foi feita para ficar no navegador: quem protege
// os dados são as regras (RLS) do supabase.sql. NUNCA coloque a service_role aqui.
window.PRACA_CONFIG = {
  supabaseUrl: '',      // ex.: 'https://abcdxyz.supabase.co'
  supabaseAnonKey: ''   // ex.: 'sb_publishable_…' ou 'eyJhbGciOiJIU…'
};

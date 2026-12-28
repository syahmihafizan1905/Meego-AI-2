//+------------------------------------------------------------------+
//|                                                  MEEGO_AI_EA.mq5 |
//|  Copies MEEGO AI signals (Telegram bot @MeegoAISignalBot) to MT5. |
//|  Get your key by sending /ea to the bot.                          |
//+------------------------------------------------------------------+
#property copyright "MEEGO AI"
#property version   "1.46"
#property description "Copies MEEGO AI gold signals into MT5: draws the zone, enters while price is in it, TP1/TP2/TP3,"
#property description "instant entries only (no limit orders). After TP1 the SL follows the bot: HOLD = entry, PROTECT = +10 pips, TP2 = TP1."
#property description "Forex and crypto signals: off until switched on in the Inputs (InpForex, InpCrypto)."
#property description "Tools > Options > Expert Advisors > Allow WebRequest for the MEEGO URL first."

#include <Trade\Trade.mqh>

input string InpKey           = "";        // MEEGO EA key (send /ea in the bot)
input string InpSymbol        = "XAUUSD";  // Your broker's gold symbol (found by itself if this one does not exist)
input double InpFixedLot      = 0.01;      // Lot of every layer, whatever the balance (0 = use the risk % instead)
input int    InpLayers        = 3;         // Layers per signal (1-10), TP1/TP2/TP3 in turn
input double InpLayerStepPips = 10;        // Zone signals: each next layer this many pips deeper in the zone (0 = all at once)
input double InpRiskPct       = 1.0;       // Risk per signal (% of balance), only when the fixed lot is 0
input double InpMaxLot        = 1.0;       // Max total lot per signal
input bool   InpScalping      = true;      // Copy Scalping signals
input bool   InpIntraday      = true;      // Copy Intraday signals
input bool   InpSwing         = true;      // Copy Swing signals (Ultimate plan)
input bool   InpSop           = true;      // Copy PR SOP signals (enters only when the dashboard is ready)
input bool   InpNews          = true;      // Copy News signals
input bool   InpRecovery      = true;      // Copy Recovery setups (after a news SL)
input int    InpMaxSignals    = 3;         // Max signals open at the same time
input int    InpMaxAgeMin     = 15;        // Skip market signals older than this (minutes)
input bool   InpMinLotIfSmall = false;     // Use the minimum lot when the risk lot is too small
input double InpBEPips        = 100;       // At this profit (pips): close half (0 = off)
input bool   InpFollowBot     = true;      // After TP1 the SL follows the bot (HOLD: entry, PROTECT: +10 pips). false = the 4 lock settings below
input double InpLock1At       = 50;        // At this profit (pips) ...
input double InpLock1         = 20;        // ... move the SL to lock this profit (pips, 0 = off)
input double InpLock2At       = 100;       // At this profit (pips) ...
input double InpLock2         = 50;        // ... move the SL to lock this profit (pips, 0 = off)
input double InpZoneTolPips   = 10;        // Entry allowed this far outside the zone (pips)
input double InpMinSLPips     = 20;        // Don't enter when the SL is closer than this (pips)
input bool   InpLimitOrders   = false;     // Allow limit orders (false = wait for the price, then enter instantly)
input bool   InpDrawZone      = true;      // Draw the zone as a shaded box
input int    InpZoneShade     = 30;        // Box strength (10 = faint, 100 = solid)
input bool   InpDrawPlan      = true;      // Draw every running signal like the bot's chart: red box to the SL, green box to the TP3, ENTRY / SL / TP lines with prices
input bool   InpMapZones      = true;      // Draw the bot's current S&D zones (M15, H1, H4)
input bool   InpMapLevels     = true;      // Draw the bot's current SNR lines (M15, H1, H4, D1): red above price, blue below
input bool   InpDrawPattern   = true;      // Chart pattern from the bot: draw it in a chart window of its own
input int    InpPollSec       = 30;        // Check for signals every N seconds
input bool   InpSendData      = true;      // Admin only: send this broker's gold prices to the bot
input long   InpMagic         = 771905;    // Magic number
input int    InpSlippage      = 50;        // Max slippage (points)
input bool   InpForex         = false;     // Copy forex signals too (EURUSD, GBPUSD, USDJPY)
input bool   InpCrypto        = false;     // Copy crypto signals too (BTCUSD, ETHUSD)
input double InpOtherLot      = 0.01;      // Forex / crypto: lot of every layer (0 = use the risk % above). Below the broker's minimum = the minimum
input double InpOtherMaxRisk  = 5;         // Forex / crypto: a full SL may lose at most this % of the balance: fewer layers, or the signal is skipped
input int    InpOtherMax      = 3;         // Forex / crypto: max signals open at the same time (not counted with gold)
input string InpOtherNames    = "";        // Forex / crypto: only if your broker uses other names, for example BTCUSD=BITCOIN,ETHUSD=ETHEREUM
input string InpUrl           = "https://euoqlrwlzxzszgzqhakv.supabase.co/functions/v1/telegram"; // MEEGO feed URL

CTrade trade;
CTrade otrade;               // forex and crypto orders
bool   g_hedging = true;
string g_status  = "starting...";
string g_sym     = "";   // the gold symbol actually traded

struct Sig
  {
   string id, id8, kind, news, sym, order, status;
   int    dir, pending, tpHit;
   double entry, sl, tp1, tp2, tp3, slNow, expireH;
   long   time, filled;   // milliseconds (UTC)
   double zLo, zHi, lifeH; // zone (0 = no zone) and how many hours the trade may stay open
   int    ready;           // 0 = the bot says wait (PR SOP dashboard not lined up yet)
   string setup;           // "SNR" = breakout + retest of a level, "" = supply / demand zone
   double level;           // SNR: the broken level
   long   bt, lvFrom;      // SNR: breakout time and first touch of the level. S&D: lvFrom = the first candle of the zone's base (ms UTC, 0 = unknown)
  };
Sig      g_sigs[];
Sig      g_oth[];                                    // forex and crypto signals (1.46)
const string O_BASE[5] = {"EURUSD", "GBPUSD", "USDJPY", "BTCUSD", "ETHUSD"};
string   g_osym[5];                                  // the broker's names
ulong    g_olook[5];                                 // when the name was looked for
struct   Note { string id8, why; ulong said; };      // why a signal is not in trade
Note     g_note[];
struct MapZ { int tf, dir; double lo, hi; long t; };
struct MapL { int tf, n; double v; long t; };
MapZ     g_mz[];
MapL     g_ml[];
bool     g_ok    = false;   // the last check worked: the header may be redrawn every second
bool     g_admin = false;   // the bot says this key is the admin's
string   g_data  = "";      // last answer to the prices sent
datetime g_fetched = 0;   // last time the feed was read (local clock)
ulong    g_work    = 0;
int      g_fast    = 0;     // the bot wants the price every N seconds (a gold signal is running), 0 = only with the normal check
ulong    g_polled  = 0;     // last normal check
ulong    g_px      = 0;     // last fast price
double   g_pxBid   = 0;     // the price sent last
#define  PIP 0.1
ulong    g_startAt = 0, g_tickAt = 0;   // the EA's start and the last new gold price (GetTickCount64)
long     g_tickMs  = 0;                 // the time of that price
uint     g_failRc  = 0;                 // why the broker refused the last order
//+------------------------------------------------------------------+
// Chart patterns (1.43): when the bot sends a chart pattern, the same drawing here.
// On THIS chart (1.45) when it is on the pattern's timeframe and no setup is readable on it: one drawing at a time, never on top of each other.
// Else in a chart window of its own, on the pattern's timeframe. The window is used again for the next pattern. Closed by hand, it stays closed until the
// bot sends a new one. Another pattern the bot sent earlier: change the timeframe of that window, or of this chart.
#define PT     "MEEGO_PT_"
#define PT_OWN "MEEGO_PTOWN"    // marks the window, also after a restart of MT5
struct Pat
  {
   long   at, last, brk, ret;    // seconds UTC: sent, the last candle then, the break, the retest (0 = none)
   int    tf, dir, ahead, fill;  // ahead = candles of room on the right; fill 1 = between the outline and the line, 2 = between the two lines
   string state, name, type, neck, side, path, rings, line;
   double target, stop;
  };
Pat    g_pat[];
long   g_pc       = 0;           // the pattern window
long   g_pd       = 0;           // the chart being drawn on: the window, or 0 = this chart
bool   g_here     = false;       // a pattern is on this chart now: no setup, zone or map drawing
string g_hereSig  = "", g_hereFit = "";
int    g_zoomWas  = -1, g_zoomSet = -1;   // this chart's zoom before the pattern needed more candles, and the zoom set for it
bool   g_ptLooked = false;
double g_box[];                  // the words drawn so far: left, right, bottom, top in pixels
string g_ptSig    = "", g_ptFit = "", g_ptHead = "", g_rings = "", g_ptSaid = "";
double g_ptHi     = 0, g_ptLo = 0;
ulong  g_ptAt     = 0;


//+------------------------------------------------------------------+
// The symbol from the Inputs; if the broker doesn't have it: the chart's symbol when it is XAUUSD with a suffix, else the first XAUUSD... symbol
string FindGold()
  {
   string want = InpSymbol;
   StringTrimLeft(want);
   StringTrimRight(want);
   if(want != "" && SymbolSelect(want, true))
      return(want);
   if(StringFind(_Symbol, "XAUUSD") == 0)
      return(_Symbol);
   for(int i = 0; i < SymbolsTotal(false); i++)
     {
      string n = SymbolName(i, false);
      if(StringFind(n, "XAUUSD") == 0 && SymbolInfoInteger(n, SYMBOL_TRADE_MODE) == SYMBOL_TRADE_MODE_FULL && SymbolSelect(n, true))
         return(n);
     }
   return("");
  }
//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpKey == "")
      Alert("MEEGO AI EA: paste your EA key in the Inputs (send /ea in the bot to get it).");
   g_sym = FindGold();
   if(g_sym == "")
     {
      Alert("MEEGO AI EA: symbol '" + InpSymbol + "' not found. Set your broker's gold symbol in the Inputs.");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(g_sym != InpSymbol)
      Print("MEEGO AI EA: using gold symbol " + g_sym);
   g_hedging = (AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
   if(!g_hedging)
      Print("MEEGO AI EA: netting account - each signal opens ONE position (TP2) instead of three.");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippage);
   trade.SetTypeFillingBySymbol(g_sym);
   otrade.SetExpertMagicNumber(InpMagic);
   for(int i = 0; i < 5; i++) { g_osym[i] = ""; g_olook[i] = 0; }
   ObjectsDeleteAll(0, "MEEGO_ZT_");   // zone lines of older versions
   ObjectsDeleteAll(0, "MEEGO_ZB_");
   g_startAt = GetTickCount64();
   g_rings = "";                       // the pattern window is drawn again after a restart
   g_ptSig = "";
   g_ptFit = "";
   g_ptLooked = false;
   g_here = false;
   g_hereSig = "";
   g_hereFit = "";
   g_zoomWas = -1;
   EventSetTimer(1);
   OnTimer();
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int reason) { EventKillTimer(); Comment(""); ObjectsDeleteAll(0, "MEEGO_Z"); ObjectsDeleteAll(0, "MEEGO_M_"); ObjectsDeleteAll(0, "MEEGO_P_"); ObjectsDeleteAll(0, PT); PatZoomBack(); if(reason == REASON_REMOVE && g_pc > 0) { ObjectsDeleteAll(g_pc, "MEEGO_PT"); ChartRedraw(g_pc); } }
void OnTick()
  {
   if(g_sym == "" || GetTickCount64() - g_work < 1000) return;   // at most once a second
   Work();
  }

//+------------------------------------------------------------------+
bool ParseSig(string line, Sig &s)
  {
   string f[];
   if(StringSplit(line, '|', f) < 19 || f[0] != "S")
      return(false);
   s.id      = f[1];
   s.id8     = StringSubstr(f[1], 0, 8);
   s.kind    = f[2];
   s.news    = f[3];
   s.sym     = f[4];
   s.dir     = (int)StringToInteger(f[5]);
   s.order   = f[6];
   s.status  = f[7];
   s.pending = (int)StringToInteger(f[8]);
   s.entry   = StringToDouble(f[9]);
   s.sl      = StringToDouble(f[10]);
   s.tp1     = StringToDouble(f[11]);
   s.tp2     = StringToDouble(f[12]);
   s.tp3     = StringToDouble(f[13]);
   s.tpHit   = (int)StringToInteger(f[14]);
   s.slNow   = StringToDouble(f[15]);
   s.time    = StringToInteger(f[16]);
   s.expireH = StringToDouble(f[17]);
   s.filled  = StringToInteger(f[18]);
   int nf    = ArraySize(f);
   s.zLo     = nf > 20 ? StringToDouble(f[19]) : 0;
   s.zHi     = nf > 20 ? StringToDouble(f[20]) : 0;
   s.lifeH   = nf > 21 ? StringToDouble(f[21]) : 0;
   s.ready   = nf > 22 ? (int)StringToInteger(f[22]) : 1;
   s.setup   = nf > 23 ? f[23] : "";
   s.level   = nf > 24 ? StringToDouble(f[24]) : 0;
   s.bt      = nf > 25 ? StringToInteger(f[25]) : 0;
   s.lvFrom  = nf > 26 ? StringToInteger(f[26]) : 0;
   if(s.zHi < s.zLo) { double z = s.zLo; s.zLo = s.zHi; s.zHi = z; }
   return(s.dir != 0 && s.entry > 0 && s.sl > 0 && s.tp1 > 0);
  }

bool Wanted(Sig &s)
  {
   if(s.sym != "XAUUSD")       return(false);
   if(s.news == "pre")         return(InpNews);
   if(s.news == "recovery")    return(InpRecovery);
   if(s.news == "after" || s.news == "ai") return(InpNews);   // 1.41: these followed the Scalping switch before
   if(s.kind == "Scalping")    return(InpScalping);
   if(s.kind == "Intraday")    return(InpIntraday);
   if(s.kind == "Swing")       return(InpSwing);
   if(s.kind == "SOP")         return(InpSop);
   return(false);
  }

string Tag(string id8, int part) { return("MEEGO|" + id8 + "|" + IntegerToString(part)); }
string IdOf(string comment)       { return(StringFind(comment, "MEEGO|") == 0 ? StringSubstr(comment, 6, 8) : ""); }
string GvDone(string id8)         { return("MEEGO_" + id8); }
string GvBE(string id8)           { return("MEEGO_B_" + id8); }   // 1 = half closed
string GvEnd(string id8)          { return("MEEGO_E_" + id8); }   // server time when the trade must be closed
string GvLay(string id8, string w) { return("MEEGO_" + w + "_" + id8); }   // instant zone ladder: N layers done, P last price, M layers wanted, Q lot
string GvBroken(string id8)       { return("MEEGO_X_" + id8); }   // server time when the zone stopped being valid
bool   HasZone(Sig &s)            { return(s.zLo > 0 && s.zHi > s.zLo); }

// How many different signals have open positions or pending orders
int OpenSignalCount()
  {
   string seen = "";
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || IsOther(PositionGetString(POSITION_SYMBOL))) continue;
      string id = IdOf(PositionGetString(POSITION_COMMENT));
      if(id == "" || StringFind(seen, id) >= 0) continue;
      seen += id + ",";
      c++;
     }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      string id = IdOf(OrderGetString(ORDER_COMMENT));
      if(id == "" || StringFind(seen, id) >= 0) continue;
      seen += id + ",";
      c++;
     }
   return(c);
  }

bool HasAny(string id8)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && IdOf(PositionGetString(POSITION_COMMENT)) == id8) return(true);
     }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetInteger(ORDER_MAGIC) == InpMagic && IdOf(OrderGetString(ORDER_COMMENT)) == id8) return(true);
     }
   return(false);
  }

// Open positions (pos = true) or pending orders (pos = false) of one signal here
int CountOf(string id8, bool pos)
  {
   int c = 0;
   if(pos) { for(int i = PositionsTotal() - 1; i >= 0; i--) { ulong t = PositionGetTicket(i); if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && IdOf(PositionGetString(POSITION_COMMENT)) == id8) c++; } }
   else    { for(int i = OrdersTotal() - 1; i >= 0; i--)    { ulong t = OrderGetTicket(i);    if(t != 0 && OrderGetInteger(ORDER_MAGIC) == InpMagic && IdOf(OrderGetString(ORDER_COMMENT)) == id8) c++; } }
   return(c);
  }
// The setup's name as the bot writes it
string SetupName(Sig &s)
  {
   string n = s.setup == "SNR" ? "SNR Breakout" : s.setup == "REJ" ? "SNR Rejection" : s.setup == "QM" ? "QM Reversal" : s.setup == "CONT" ? "Continuation"
            : s.setup == "PAT" ? "Chart Pattern" : s.setup == "BRK8" ? "8 AM Break" : s.setup == "KING" ? "Zone King" : s.news == "pre" ? "News" : s.news == "recovery" ? "Recovery" : s.news == "after" ? "After News" : s.news == "ai" ? "AI News"
            : s.kind == "SOP" ? "PR SOP" : HasZone(s) ? "S&D" : "";
   return((n != "" ? n + " " : "") + s.kind);
  }
// Header line (1.37, admin: "bagitau sekali EA tengah entry setup apa"): every signal this EA has trades or limit orders for
string TradingText()
  {
   string r = "", w = "";
   int shown = 0;
   for(int i = 0; i < ArraySize(g_sigs); i++)
     {
      int p = CountOf(g_sigs[i].id8, true), o = CountOf(g_sigs[i].id8, false);
      if(p + o == 0)
        {
         string now = PipsText(g_sigs[i]);
         if(now != "" && shown++ < 3) w += "\nSIGNAL (not in trade): " + (g_sigs[i].dir > 0 ? "BUY " : "SELL ") + SetupName(g_sigs[i]) + " @ " + DoubleToString(g_sigs[i].entry, 2) + now;
         continue;
        }
      r += "\nIN TRADE: " + (g_sigs[i].dir > 0 ? "BUY " : "SELL ") + SetupName(g_sigs[i]) + " @ " + DoubleToString(g_sigs[i].entry, 2) + PipsText(g_sigs[i]) + " | SL " + DoubleToString(g_sigs[i].slNow > 0 ? g_sigs[i].slNow : g_sigs[i].sl, 2)
         + " | TP " + DoubleToString(g_sigs[i].tp1, 2) + " / " + DoubleToString(g_sigs[i].tp2, 2) + " / " + DoubleToString(g_sigs[i].tp3, 2)
         + (g_sigs[i].tpHit > 0 ? " | TP" + IntegerToString(g_sigs[i].tpHit) + " hit" : "") + " | " + (p > 0 ? IntegerToString(p) + " open" : "") + (p > 0 && o > 0 ? ", " : "") + (o > 0 ? IntegerToString(o) + " waiting at limit" : "");
     }
   return((r == "" ? "\nIN TRADE: none" : r) + w);
  }

// Lot for a stop distance (price units) so that a full SL loses InpRiskPct of the balance
double RiskLot(double dist)
  {
   double tv = SymbolInfoDouble(g_sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tv <= 0) tv = SymbolInfoDouble(g_sym, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(g_sym, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0 || dist <= 0) return(0);
   double risk = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0;
   return(MathMin(risk / (dist / ts * tv), InpMaxLot));
  }
double NormLot(double v)
  {
   double st = SymbolInfoDouble(g_sym, SYMBOL_VOLUME_STEP);
   if(st <= 0) st = 0.01;
   return(NormalizeDouble(MathFloor(v / st + 1e-9) * st, 2));
  }

//+------------------------------------------------------------------+
// Open a new signal in layers: at market, as limit orders of a limit signal, or (zoneLimit > 0) as limit orders at the zone
bool OpenSignal(Sig &s, double zoneLimit = 0)
  {
   g_failRc = 0;
   int    dg  = (int)SymbolInfoInteger(g_sym, SYMBOL_DIGITS);
   double ask = SymbolInfoDouble(g_sym, SYMBOL_ASK), bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return(false);
   bool limit = (zoneLimit > 0 || (s.order == "limit" && s.pending == 1));
   double lp = zoneLimit > 0 ? zoneLimit : s.entry;
   if(limit && ((s.dir > 0 && ask <= lp) || (s.dir < 0 && bid >= lp))) limit = false; // already at a better price
   if(limit && !InpLimitOrders) return(false);
   double mkt = (s.dir > 0 ? ask : bid);
   // market signals without a zone keep the same distances from your broker's price; zones and limit orders use the signal's prices
   double delta = (limit || s.order == "limit" || HasZone(s)) ? 0.0 : mkt - s.entry;
   double sl = NormalizeDouble(s.sl + delta, dg);
   double ref = limit ? lp : mkt;
   if((ref - sl) * s.dir <= 0) { Print("MEEGO AI EA: skip ", s.id8, " - price already past the SL"); return(false); }
   if(MathAbs(ref - sl) < InpMinSLPips * PIP) return(false);     // too close to the SL for now

   bool three = (s.tp2 > 0 && s.tp3 > 0);
   int  layers = g_hedging ? (int)MathMax(1, MathMin(10, InpLayers)) : 1;
   double minL = SymbolInfoDouble(g_sym, SYMBOL_VOLUME_MIN), part;
   if(InpFixedLot > 0)
      part = MathMax(minL, NormLot(MathMin(InpFixedLot, InpMaxLot / layers)));
   else
     {
      double total = RiskLot(MathAbs(ref - sl));
      layers = (int)MathMax(1, MathMin(layers, MathFloor(total / minL + 1e-9)));   // fewer layers when the risk lot is small
      part = NormLot(total / layers);
      if(part < minL)
        {
         if(!InpMinLotIfSmall)
           {
            Print("MEEGO AI EA: skip ", s.id8, " - balance too small for ", DoubleToString(InpRiskPct, 2), "% risk (needs ", DoubleToString(minL, 2), " lot)");
            GlobalVariableSet(GvDone(s.id8), 3);
            return(false);
           }
         part = minL;
        }
     }
   double lots[10], tps[10];
   int parts = layers;
   for(int i = 0; i < parts; i++)
     {
      lots[i] = part;
      int k = (parts == 1) ? 1 : i % 3;                          // one layer: TP2
      tps[i] = !three ? s.tp1 : (k == 0 ? s.tp1 : k == 1 ? s.tp2 : s.tp3);
     }

   // zone signals with limit orders: one limit order every InpLayerStepPips, deeper in the zone.
   // instant zone signals: one layer now at the market, the next ones at market each time the price goes InpLayerStepPips deeper (AddLayers)
   bool   spread = HasZone(s) && InpLayerStepPips > 0 && parts > 1 && limit;
   bool   ladder = HasZone(s) && InpLayerStepPips > 0 && parts > 1 && !limit;
   double far = s.dir > 0 ? MathMin(s.zLo, s.entry) : MathMax(s.zHi, s.entry);
   int ok = 0;
   for(int i = 0; i < (ladder ? 1 : parts); i++)
     {
      bool   lim = limit;
      double at = ref;
      if(spread && i > 0)
        {
         at = ref - s.dir * i * InpLayerStepPips * PIP;
         if((at - far) * s.dir < 0) at = far;                      // not past the far edge of the zone
         if(MathAbs(at - sl) < InpMinSLPips * PIP) continue;      // too close to the SL
         lim = MathAbs(at - ref) >= 1 * PIP || limit;            // at the price already: like the first layer
        }
      double tp = NormalizeDouble(tps[i] + delta, dg);
      if((tp - at) * s.dir <= 0) continue; // this TP is already behind the price
      string c = Tag(s.id8, i + 1);
      bool r;
      if(lim)
        {
         double price = NormalizeDouble(at, dg);
         r = (s.dir > 0) ? trade.BuyLimit(lots[i], price, g_sym, sl, tp, ORDER_TIME_GTC, 0, c)
                         : trade.SellLimit(lots[i], price, g_sym, sl, tp, ORDER_TIME_GTC, 0, c);
        }
      else
         r = (s.dir > 0) ? trade.Buy(lots[i], g_sym, 0, sl, tp, c)
                         : trade.Sell(lots[i], g_sym, 0, sl, tp, c);
      if(r && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL)) ok++;
      else
        {
         g_failRc = trade.ResultRetcode();
         Print("MEEGO AI EA: order failed for ", s.id8, " part ", i + 1, ": ", g_failRc, " ", trade.ResultRetcodeDescription());
         if(ok == 0 && (g_failRc == TRADE_RETCODE_NO_MONEY || g_failRc == TRADE_RETCODE_MARKET_CLOSED)) break;   // the other parts would be refused too
        }
     }
   if(ok > 0)
     {
      GlobalVariableSet(GvDone(s.id8), 1);
      if(s.lifeH > 0) GlobalVariableSet(GvEnd(s.id8), (double)TimeCurrent() + s.lifeH * 3600.0);
      if(ladder)
        {
         GlobalVariableSet(GvLay(s.id8, "N"), 1);
         GlobalVariableSet(GvLay(s.id8, "P"), mkt);
         GlobalVariableSet(GvLay(s.id8, "M"), parts);
         GlobalVariableSet(GvLay(s.id8, "Q"), part);
        }
      Print("MEEGO AI EA: opened ", s.kind, " ", (s.dir > 0 ? "BUY" : "SELL"), (limit ? " LIMIT " : " "), s.id8, " parts ", ok);
     }
   return(ok > 0);
  }

//+------------------------------------------------------------------+
// Follow the signal: remove pending orders when it ends; close positions only when it was closed by the time limit.
// SL, TP and breakeven are handled here in MT5 (see ManageBE), not by the bot.
void Manage(Sig &s)
  {
   bool ended   = (s.status != "running");
   double age   = (double)TimeGMT() - s.time / 1000.0;
   bool expired = (s.pending == 1 && age > s.expireH * 3600.0) || (s.lifeH > 0 && s.pending != 1 && age > s.lifeH * 3600.0);
   if(HasZone(s) && s.tpHit > 0) expired = true;                 // TP1 reached without us: the zone orders are too late
   if(HasZone(s) && (s.status == "running" || HasAny(s.id8)) && ZoneBroken(s) > 0) expired = true;   // the zone is broken: no limit orders left in it
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetInteger(ORDER_MAGIC) != InpMagic || IdOf(OrderGetString(ORDER_COMMENT)) != s.id8) continue;
      if(ended || expired) trade.OrderDelete(t);
      else if(!InpLimitOrders && trade.OrderDelete(t) && !HasAny(s.id8))   // left by an older version: wait for the price instead
         GlobalVariableDel(GvDone(s.id8));
     }
   if(s.status != "closed" && s.status != "cancelled") return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && IdOf(PositionGetString(POSITION_COMMENT)) == s.id8) trade.PositionClose(t);
     }
  }

// Positions of one signal, the nearest TP first
int Tickets(string id8, ulong &tk[])
  {
   double d[];
   ArrayResize(tk, 0);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || IdOf(PositionGetString(POSITION_COMMENT)) != id8) continue;
      double dist = MathAbs(PositionGetDouble(POSITION_TP) - PositionGetDouble(POSITION_PRICE_OPEN));
      int n = ArraySize(tk), k = n;
      ArrayResize(tk, n + 1);
      ArrayResize(d, n + 1);
      while(k > 0 && d[k - 1] > dist) { tk[k] = tk[k - 1]; d[k] = d[k - 1]; k--; }
      tk[k] = t;
      d[k] = dist;
     }
   return(ArraySize(tk));
  }

// Half of what is open: half of every position when the lots allow it, otherwise whole positions with the nearest TP
void CloseHalf(ulong &tk[])
  {
   double minL = SymbolInfoDouble(g_sym, SYMBOL_VOLUME_MIN), total = 0;
   bool   each = true;
   int    n = ArraySize(tk);
   for(int i = 0; i < n; i++)
      if(PositionSelectByTicket(tk[i]))
        {
         double v = PositionGetDouble(POSITION_VOLUME), h = NormLot(v / 2.0);
         total += v;
         if(h < minL || v - h < minL - 1e-9) each = false;
        }
   if(each)
     {
      for(int i = 0; i < n; i++)
         if(PositionSelectByTicket(tk[i])) trade.PositionClosePartial(tk[i], NormLot(PositionGetDouble(POSITION_VOLUME) / 2.0));
      return;
     }
   double left = total / 2.0 + 1e-9;
   for(int i = 0; i < n - 1; i++)                 // always keep the last one
      if(PositionSelectByTicket(tk[i]))
        {
         double v = PositionGetDouble(POSITION_VOLUME);
         if(v > left) break;
         if(trade.PositionClose(tk[i])) left -= v;
        }
  }

// Where the SL belongs, in pips of profit from the open (-1000 = leave it).
// follow: after TP1 the bot decides (botPips = its SL from the entry: 0 = hold, +10 = protect, TP1's distance after TP2).
// Until its answer is here (it is read every InpPollSec seconds) a price at TP1 already moves the SL to the entry.
double LockPips(bool follow, int tpHit, double botPips, double gain, double tp1Pips, double at1, double lock1, double at2, double lock2)
  {
   if(follow)
     {
      if(tpHit > 0 && botPips > -0.5) return(botPips);
      if(tp1Pips > 0 && gain >= tp1Pips) return(0);
      return(-1000);
     }
   if(lock2 > 0 && gain >= at2) return(lock2);
   if(lock1 > 0 && gain >= at1) return(lock1);
   return(-1000);
  }
int SigIndex(string id8)
  {
   for(int i = 0; i < ArraySize(g_sigs); i++) if(g_sigs[i].id8 == id8) return(i);
   return(-1);
  }
// At +InpBEPips: close half. The SL: see LockPips (never back). A signal the bot no longer sends uses the lock settings.
// At +InpLock1At / +InpLock2At: SL moves into profit by InpLock1 / InpLock2 pips (never back).
// Also closes trades whose time is up.
void ManageBE()
  {
   if(Quiet()) return;                             // gold is closed: the broker refuses every change until it opens
   int    dg = (int)SymbolInfoInteger(g_sym, SYMBOL_DIGITS);
   double pt = SymbolInfoDouble(g_sym, SYMBOL_POINT);
   double gap = MathMax(5 * PIP, (SymbolInfoInteger(g_sym, SYMBOL_TRADE_STOPS_LEVEL) + 5) * pt);   // the SL must stay this far from the price
   bool   canTrade = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED);
   string seen = "";
   string ids[];
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || IsOther(PositionGetString(POSITION_SYMBOL))) continue;
      string id = IdOf(PositionGetString(POSITION_COMMENT));
      if(id == "" || StringFind(seen, id) >= 0) continue;
      seen += id + ",";
      int n = ArraySize(ids);
      ArrayResize(ids, n + 1);
      ids[n] = id;
     }
   for(int k = 0; k < ArraySize(ids); k++)
     {
      ulong tk[];
      int n = Tickets(ids[k], tk);
      if(n == 0) continue;
      if(GlobalVariableCheck(GvEnd(ids[k])) && (double)TimeCurrent() >= GlobalVariableGet(GvEnd(ids[k])))
        {
         for(int i = 0; i < n; i++) trade.PositionClose(tk[i]);
         Print("MEEGO AI EA: time limit, closed ", ids[k]);
         continue;
        }
      if(!canTrade || !PositionSelectByTicket(tk[0])) continue;
      double bid = SymbolInfoDouble(g_sym, SYMBOL_BID), ask = SymbolInfoDouble(g_sym, SYMBOL_ASK);
      bool   buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double gain = (buy ? bid - PositionGetDouble(POSITION_PRICE_OPEN) : PositionGetDouble(POSITION_PRICE_OPEN) - ask) / PIP;
      if(InpBEPips > 0 && gain >= InpBEPips && !GlobalVariableCheck(GvBE(ids[k])))
        {
         GlobalVariableSet(GvBE(ids[k]), 1);      // set first, so half is never closed twice
         CloseHalf(tk);
         Print("MEEGO AI EA: +", DoubleToString(gain, 0), " pips, closed half of ", ids[k]);
         n = Tickets(ids[k], tk);
        }
      int    si = SigIndex(ids[k]);
      bool   follow = InpFollowBot && si >= 0;
      double bot = follow ? (g_sigs[si].slNow - g_sigs[si].entry) * g_sigs[si].dir / PIP : 0, tp1 = follow ? (g_sigs[si].tp1 - g_sigs[si].entry) * g_sigs[si].dir / PIP : 0;
      for(int i = 0; i < n; i++)
        {
         if(!PositionSelectByTicket(tk[i])) continue;
         double open = PositionGetDouble(POSITION_PRICE_OPEN), cur = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
         double g = gain, b = bot;                       // each layer has its own open; a zone signal's TPs are prices, not distances
         if(follow)
           {
            g = (buy ? bid - open : open - ask) / PIP;
            if(HasZone(g_sigs[si])) g = tp1 + ((buy ? bid : ask) - g_sigs[si].tp1) * g_sigs[si].dir / PIP;
            if(HasZone(g_sigs[si]) && g_sigs[si].tpHit > 1) b = (g_sigs[si].slNow - open) * g_sigs[si].dir / PIP;
           }
         double lock = LockPips(follow, follow ? g_sigs[si].tpHit : 0, b, g, tp1, InpLock1At, InpLock1, InpLock2At, InpLock2);
         if(lock <= -1000) continue;
         double sl = NormalizeDouble(open + (buy ? lock : -lock) * PIP, dg);
         if(cur != 0 && (buy ? cur >= sl - pt / 2 : cur <= sl + pt / 2)) continue;   // already there or better
         if(buy ? sl > bid - gap : sl < ask + gap) continue;                       // too close to the price for now
         if(trade.PositionModify(tk[i], sl, tp))
            Print("MEEGO AI EA: +", DoubleToString(gain, 0), " pips, SL of ", ids[k], " to ", DoubleToString(sl, dg), " (+", DoubleToString(lock, 0), " pips", (follow && g_sigs[si].tpHit > 0 ? ", bot" : ""), ")");
        }
     }
  }

//+------------------------------------------------------------------+
// a and b mixed: k = 0 gives b, 1 gives a (looks see-through when b is the chart background)
color Mix(color a, color b, double k)
  {
   int r = (int)MathRound((a & 0xFF) * k + (b & 0xFF) * (1 - k)), g = (int)MathRound(((a >> 8) & 0xFF) * k + ((b >> 8) & 0xFF) * (1 - k)),
       bl = (int)MathRound(((a >> 16) & 0xFF) * k + ((b >> 16) & 0xFF) * (1 - k));
   return((color)(r | (g << 8) | (bl << 16)));
  }
// Where the boxes and their prices end: a few candles past the last gold candle. Not TimeCurrent(): that clock runs on with the other symbols while gold is
// closed, and the boxes ran off the screen with their ENTRY / SL / TP prices (1.43)
datetime BoxEnd()
  {
   datetime last = iTime(_Symbol, _Period, 0);
   return((last > 0 ? last : TimeCurrent()) + LabelBars() * PeriodSeconds());
  }
// Filled box behind the candles, from the signal to a little past the last candle
void DrawBox(string name, datetime t1, double lo, double hi, color c, string text)
  {
   datetime t2 = BoxEnd();
   if(ObjectFind(0, name) < 0)
     {
      ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, hi, t2, lo);
      ObjectSetInteger(0, name, OBJPROP_FILL, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
     }
   double k = MathMax(10, MathMin(100, InpZoneShade)) / 100.0;
   ObjectSetInteger(0, name, OBJPROP_COLOR, Mix(c, (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND), k));
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, text);
   ObjectMove(0, name, 0, t1, hi);
   ObjectMove(0, name, 1, t2, lo);
  }
// Horizontal line from the signal to the right edge
void DrawRay(string name, datetime t1, double price, color c, int width, ENUM_LINE_STYLE style, string text, datetime t2 = 0)
  {
   bool ray = (t2 == 0);
   if(ray) t2 = t1 + 60;
   if(ObjectFind(0, name) < 0)
     {
      ObjectCreate(0, name, OBJ_TREND, 0, t1, price, t2, price);
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, ray);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
     }
   ObjectSetInteger(0, name, OBJPROP_COLOR, c);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
   ObjectSetInteger(0, name, OBJPROP_STYLE, style);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, text);
   ObjectMove(0, name, 0, t1, price);
   ObjectMove(0, name, 1, t2, price);
  }
// Text on the chart, above (support) or below (resistance) the line, at the signal
void DrawLabel(string name, datetime t, double price, color c, string text, bool above)
  {
   if(ObjectFind(0, name) < 0)
     {
      ObjectCreate(0, name, OBJ_TEXT, 0, t, price);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, name, OBJPROP_FONT, "Arial Bold");
     }
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, above ? ANCHOR_LEFT_LOWER : ANCHOR_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_COLOR, c);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectMove(0, name, 0, t, price);
  }
// 1.42 (admin, 25 Dec 2026, "ikut macam dia tanda zone"): the box starts at the first candle of the base, has a border, and its name is inside.
// The name goes where no candle is, nearest to the middle of the box (also in the space right of the last candle, clear of the SL line and its label);
// without room for it, just outside the box, over its start. "SUPPLY ZONE" is shortened to "SUPPLY" when only that fits. sl = 0: no trade plan on the chart.
void ZoneName(string name, string frame, datetime t1, double lo, double hi, color c, string text, bool demand, double sl)
  {
   int      fut = LabelBars();
   datetime t2 = BoxEnd();
   if(ObjectFind(0, frame) < 0)
     {
      ObjectCreate(0, frame, OBJ_RECTANGLE, 0, t1, hi, t2, lo);
      ObjectSetInteger(0, frame, OBJPROP_FILL, false);
      ObjectSetInteger(0, frame, OBJPROP_BACK, true);
      ObjectSetInteger(0, frame, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, frame, OBJPROP_HIDDEN, true);
     }
   ObjectSetInteger(0, frame, OBJPROP_COLOR, c);
   ObjectMove(0, frame, 0, t1, hi);
   ObjectMove(0, frame, 1, t2, lo);
   int    px = 1 << (int)ChartGetInteger(0, CHART_SCALE), first = (int)ChartGetInteger(0, CHART_FIRST_VISIBLE_BAR);
   double span = ChartGetDouble(0, CHART_PRICE_MAX) - ChartGetDouble(0, CHART_PRICE_MIN), high = (double)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
   uint   w = 0, h = 0;
   for(int n = 0; n < 6 && span > 0 && high > 0; n++)
     {
      int size = 12 - 2 * (n % 3);
      if(n == 3) StringReplace(text, " ZONE", "");
      TextSetFont("Arial Bold", -10 * size);
      TextGetSize(text, w, h);
      double half = (h / 2.0 + 1) * span / high, room = 20 * span / high;
      if(hi - lo < 2 * half) continue;                                                   // the box is thinner than the text
      int need = (int)MathCeil((w + 12.0) / px), b1 = iBarShift(_Symbol, _Period, t1);
      if(first > 0 && b1 > first) b1 = first;                                            // the zone starts left of the screen
      int last = MathMax(-fut, first - (int)ChartGetInteger(0, CHART_VISIBLE_BARS) + 1 - fut);
      double want = (b1 - fut) / 2.0;
      for(int k = 0; k < 3; k++)                                                         // the middle of the box, along its far edge, along its near edge
        {
         double mid = k == 0 ? (lo + hi) / 2 : ((k == 1) == demand) ? lo + half : hi - half;
         bool   sl0 = (sl > 0 && mid - half < sl + room && mid + half > sl - room);       // the SL line or its label is there, right of the candles
         int    best = INT_MAX, at = 0, run = 0;
         for(int b = b1 - 1; b >= last; b--)
           {
            bool clear = b < 0 ? !sl0 : (iHigh(_Symbol, _Period, b) < mid - half || iLow(_Symbol, _Period, b) > mid + half);
            run = clear ? run + 1 : 0;
            int c0 = b + need / 2, d = (int)MathRound(MathAbs(c0 - want));
            if(run >= need && d < best) { best = d; at = c0; }
           }
         if(best == INT_MAX) continue;
         DrawLabel(name, at >= 0 ? iTime(_Symbol, _Period, at) : iTime(_Symbol, _Period, 0) - at * PeriodSeconds(), mid, (color)ChartGetInteger(0, CHART_COLOR_FOREGROUND), text, false);
         ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_CENTER);
         ObjectSetInteger(0, name, OBJPROP_FONTSIZE, size);
         return;
        }
     }
   if(StringFind(text, "ZONE") < 0) text += " ZONE";
   DrawLabel(name, t1, demand ? lo : hi, c, text, !demand);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
  }
// The zone box (SNR: the level line, blue = support, red = resistance) and the entry line stay while the zone is valid and the signal is running or its trade is open
void DrawZones()
  {
   string keep = "";
   int only = InpDrawPlan ? NewestSig() : -1;   // 1.36: with the trade plan on, only the newest signal's zone (no overlapping drawings)
   if(InpDrawZone && _Symbol == g_sym && !g_here)
      for(int i = 0; i < ArraySize(g_sigs); i++)
        {
         if((InpDrawPlan && i != only) || !HasZone(g_sigs[i]) || !Wanted(g_sigs[i]) || (g_sigs[i].status != "running" && !HasAny(g_sigs[i].id8)) || !ZoneValid(g_sigs[i])) continue;
         color  c = g_sigs[i].dir > 0 ? clrMediumSeaGreen : clrTomato;
         string t = "MEEGO " + g_sigs[i].kind + (g_sigs[i].dir > 0 ? " demand" : " supply") + " zone " + DoubleToString(g_sigs[i].zLo, 2) + " - " + DoubleToString(g_sigs[i].zHi, 2);
         long   off = (long)MathRound(((double)TimeTradeServer() - (double)TimeGMT()) / 1800.0) * 1800;   // server clock - UTC
         datetime t1 = (datetime)(g_sigs[i].time / 1000 + off);
         if(g_sigs[i].setup == "SNR" && g_sigs[i].level > 0)
           {
            bool sup = g_sigs[i].dir > 0;   // a broken resistance is support now (BUY), a broken support is resistance (SELL)
            string nm = (sup ? "RBS " : "SBR ") + DoubleToString(g_sigs[i].level, 2);   // resistance became support / support became resistance
            // old role (resistance for RBS) from the first touch to the breakout, new role from the breakout on
            datetime tb = g_sigs[i].bt > 0 ? (datetime)(g_sigs[i].bt / 1000 + off) : t1;
            if(g_sigs[i].bt > 0 && g_sigs[i].lvFrom > 0 && g_sigs[i].lvFrom < g_sigs[i].bt)
              {
               DrawRay("MEEGO_ZO_" + g_sigs[i].id8, (datetime)(g_sigs[i].lvFrom / 1000 + off), g_sigs[i].level, sup ? clrRed : clrDodgerBlue, 3, STYLE_SOLID,
                       "MEEGO SNR " + (sup ? "resistance " : "support ") + DoubleToString(g_sigs[i].level, 2) + " before the breakout", tb);
               DrawLabel("MEEGO_ZP_" + g_sigs[i].id8, (datetime)(g_sigs[i].lvFrom / 1000 + off), g_sigs[i].level, sup ? clrRed : clrDodgerBlue, sup ? "RESISTANCE" : "SUPPORT", !sup);
              }
            DrawRay("MEEGO_ZL_" + g_sigs[i].id8, tb, g_sigs[i].level, sup ? clrDodgerBlue : clrRed, 3, STYLE_SOLID,
                    "MEEGO SNR " + g_sigs[i].kind + " " + nm + (sup ? " (resistance broken, back to retest it)" : " (support broken, back to retest it)"));
            DrawLabel("MEEGO_ZN_" + g_sigs[i].id8, tb, g_sigs[i].level, sup ? clrDodgerBlue : clrRed, nm + (sup ? " SUPPORT" : " RESISTANCE"), sup);
           }
         else
           {
            bool snd = StringLen(g_sigs[i].setup) == 0 && g_sigs[i].lvFrom > 0;   // S&D: from the base, not from the signal
            if(snd) t1 = (datetime)(g_sigs[i].lvFrom / 1000 + off);
            DrawBox("MEEGO_ZR_" + g_sigs[i].id8, t1, g_sigs[i].zLo, g_sigs[i].zHi, c, t);
            if(snd) ZoneName("MEEGO_ZC_" + g_sigs[i].id8, "MEEGO_ZF_" + g_sigs[i].id8, t1, g_sigs[i].zLo, g_sigs[i].zHi, c, g_sigs[i].dir > 0 ? "DEMAND ZONE" : "SUPPLY ZONE", g_sigs[i].dir > 0, InpDrawPlan ? g_sigs[i].sl : 0);
            t1 = (datetime)(g_sigs[i].time / 1000 + off);
           }
         if(!InpDrawPlan) DrawRay("MEEGO_ZE_" + g_sigs[i].id8, t1, g_sigs[i].entry, clrWhite, 1, STYLE_DOT, "MEEGO " + g_sigs[i].kind + " entry " + DoubleToString(g_sigs[i].entry, 2));
         keep += g_sigs[i].id8 + ",";
        }
   for(int i = ObjectsTotal(0) - 1; i >= 0; i--)
     {
      string nm = ObjectName(0, i);
      if(StringFind(nm, "MEEGO_Z") == 0 && StringFind(keep, StringSubstr(nm, 9)) < 0) ObjectDelete(0, nm);
     }
   ChartRedraw();
  }

// The trade plan of every running signal (EA 1.35, admin 24 Dec 2026: "ea buat mcm bot tu buat supaya senang nak tengok"):
// from the signal candle to the right, a red box entry -> SL and a green box entry -> TP3, the ENTRY / SL / TP1 / TP2 / TP3 lines and their prices.
// Only ONE plan at a time (1.36, admin: "terabur, kalau bot bagi setup je baru tanda, jangan bertindih"): the newest signal the bot sent that is still
// running (or whose trade is still open here). A new setup replaces it. Drawing only, it never touches a trade.
void PlanRect(string name, datetime t1, datetime t2, double a, double b, color c, double k)
  {
   if(ObjectFind(0, name) < 0)
     {
      ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, a, t2, b);
      ObjectSetInteger(0, name, OBJPROP_FILL, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
     }
   ObjectSetInteger(0, name, OBJPROP_COLOR, Mix(c, (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND), k));
   ObjectMove(0, name, 0, t1, a);
   ObjectMove(0, name, 1, t2, b);
  }
void PlanLine(string name, datetime t1, datetime t2, double price, color c, int width, ENUM_LINE_STYLE style, string text)
  {
   DrawRay(name, t1, price, c, width, style, text, t2);
   // the label sits above its line, or below it when the current price line would run through it (1.38)
   double hpx = (double)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS), perPx = hpx > 0 ? (ChartGetDouble(0, CHART_PRICE_MAX) - ChartGetDouble(0, CHART_PRICE_MIN)) / hpx : 0;
   double bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   bool   under = (bid > 0 && bid >= price && bid - price < 18 * perPx);
   string lb = name + "_T";
   if(ObjectFind(0, lb) < 0)
     {
      ObjectCreate(0, lb, OBJ_TEXT, 0, t2, price);
      ObjectSetInteger(0, lb, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, lb, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, lb, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, lb, OBJPROP_FONT, "Arial Bold");
     }
   ObjectSetInteger(0, lb, OBJPROP_ANCHOR, under ? ANCHOR_RIGHT_UPPER : ANCHOR_RIGHT_LOWER);
   ObjectSetInteger(0, lb, OBJPROP_COLOR, c);
   ObjectSetString(0, lb, OBJPROP_TEXT, text);
   ObjectMove(0, lb, 0, t2, price);
  }
// Which signal to draw (1.37, admin: "kalau setup dah kena TP atau SL baru tukar, atau bila EA dah entry setup lain baru tukar"):
// the newest signal this EA has trades / orders for, so the drawing stays until that trade ends (TP or SL) or the EA enters a newer setup;
// with no trade here, the newest running signal that can still be entered (1.38, admin: "kalau takde setup tak payah letak"):
// once its TP1 or SL is reached without a trade here, the drawing goes. -1 = none
bool StillEntry(Sig &s)
  {
   if(s.status != "running" || s.tpHit > 0) return(false);
   double p = s.dir > 0 ? SymbolInfoDouble(g_sym, SYMBOL_BID) : SymbolInfoDouble(g_sym, SYMBOL_ASK);
   if(p <= 0 || s.pending == 1) return(true);
   return((p - s.sl) * s.dir > 0 && (s.tp1 - p) * s.dir > 0);
  }
int NewestSig()
  {
   int  best = -1;
   bool open = false;
   for(int i = 0; i < ArraySize(g_sigs); i++)
     {
      if(!Wanted(g_sigs[i])) continue;
      bool h = HasAny(g_sigs[i].id8);
      if(!h && !StillEntry(g_sigs[i])) continue;
      if(best < 0 || (h && !open) || (h == open && g_sigs[i].time > g_sigs[best].time)) { best = i; open = h; }
     }
   return(best);
  }
// How many candles past the last one the box ends, so the prices are written beside the candles, not on them (1.38);
// never more than the empty space on the right of the chart
int LabelBars()
  {
   int px = 1 << (int)ChartGetInteger(0, CHART_SCALE), need = (int)MathCeil(105.0 / px) + 1;
   if(!ChartGetInteger(0, CHART_SHIFT)) return(MathMin(12, need));
   int room = (int)(ChartGetInteger(0, CHART_WIDTH_IN_PIXELS) * ChartGetDouble(0, CHART_SHIFT_SIZE) / 100.0 / px) - 1;
   return(MathMax(4, MathMin(need, room)));
  }
void DrawPlans()
  {
   string keep = "";
   int best = (InpDrawPlan && _Symbol == g_sym && !g_here) ? NewestSig() : -1;
   if(best >= 0)
        {
         Sig s = g_sigs[best];
         long     off = (long)MathRound(((double)TimeTradeServer() - (double)TimeGMT()) / 1800.0) * 1800;   // server clock - UTC
         datetime t1 = (datetime)(s.time / 1000 + off), t2 = BoxEnd();
         double   far = s.tp3 > 0 ? s.tp3 : s.tp2 > 0 ? s.tp2 : s.tp1;
         string   p = "MEEGO_P_" + s.id8 + "_", w = s.dir > 0 ? "BUY" : "SELL", nm = SetupName(s);
         // 1.38: once the SL has moved, the old SL and its red box go; an SL at the entry shares the entry's label
         double hpx = (double)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS), perPx = hpx > 0 ? (ChartGetDouble(0, CHART_PRICE_MAX) - ChartGetDouble(0, CHART_PRICE_MIN)) / hpx : 0;
         bool   moved = (s.slNow > 0 && MathAbs(s.slNow - s.sl) > _Point), atEntry = (moved && MathAbs(s.slNow - s.entry) <= MathMax(_Point, 18 * perPx));
         PlanRect(p + "G", t1, t2, s.entry, far, clrMediumSeaGreen, 0.22);
         if(moved) { ObjectDelete(0, p + "R"); ObjectsDeleteAll(0, p + "S"); }
         else
           {
            PlanRect(p + "R", t1, t2, s.entry, s.sl, clrTomato, 0.28);
            PlanLine(p + "S", t1, t2, s.sl, clrTomato, 1, STYLE_DASH, "SL " + DoubleToString(s.sl, 2));
           }
         bool same = (atEntry && MathAbs(s.slNow - s.entry) <= _Point);
         PlanLine(p + "E", t1, t2, s.entry, clrWhite, 2, STYLE_SOLID, (s.order == "limit" ? "LIMIT " : "ENTRY ") + DoubleToString(s.entry, 2) + (same ? " = SL" : atEntry ? " | SL " + DoubleToString(s.slNow, 2) : ""));
         if(moved && !atEntry) PlanLine(p + "N", t1, t2, s.slNow, clrOrange, 1, STYLE_DOT, "SL " + DoubleToString(s.slNow, 2));
         else ObjectsDeleteAll(0, p + "N");
         // the setup's name under the box, away from the prices
         DrawLabel(p + "W", t1, MathMin(MathMin(s.entry, far), moved ? s.entry : s.sl), s.dir > 0 ? clrMediumSeaGreen : clrTomato, w + " " + nm, false);
         double tp[3]; tp[0] = s.tp1; tp[1] = s.tp2; tp[2] = s.tp3;
         for(int k = 0; k < 3; k++)
           {
            if(tp[k] <= 0 || (k > 0 && MathAbs(tp[k] - tp[k - 1]) < _Point)) { ObjectsDeleteAll(0, p + "T" + IntegerToString(k + 1)); continue; }
            PlanLine(p + "T" + IntegerToString(k + 1), t1, t2, tp[k], clrMediumSeaGreen, 1, STYLE_DASH, "TP" + IntegerToString(k + 1) + " " + DoubleToString(tp[k], 2) + (s.tpHit > k ? "  HIT" : ""));
           }
         keep += s.id8 + ",";
        }
   for(int i = ObjectsTotal(0) - 1; i >= 0; i--)
     {
      string nm = ObjectName(0, i);
      if(StringFind(nm, "MEEGO_P_") == 0 && StringFind(keep, StringSubstr(nm, 8, 8)) < 0) ObjectDelete(0, nm);
     }
   ChartRedraw();
  }

bool ParsePat(string line, Pat &p)
  {
   string f[];
   if(StringSplit(line, '|', f) < 18) return(false);
   p.line = line;
   p.at = StringToInteger(f[1]);     p.tf = (int)StringToInteger(f[2]);  p.dir = (int)StringToInteger(f[3]);
   p.state = f[4];                   p.name = f[5];                      p.type = f[6];
   p.target = StringToDouble(f[7]);  p.stop = StringToDouble(f[8]);      p.last = StringToInteger(f[9]);
   p.ahead = (int)MathMax(5, StringToInteger(f[10]));
   p.neck = f[11];                   p.side = f[12];                     p.path = f[13];  p.rings = f[14];
   p.brk = StringToInteger(f[15]);   p.ret = StringToInteger(f[16]);     p.fill = (int)StringToInteger(f[17]);
   return(p.at > 0 && p.dir != 0 && p.target > 0 && StringLen(p.neck) > 0 && StringLen(p.path) > 0);
  }
ENUM_TIMEFRAMES PatTf(int m)
  {
   if(m == 1) return(PERIOD_M1);
   if(m == 3) return(PERIOD_M3);
   if(m == 5) return(PERIOD_M5);
   if(m == 15) return(PERIOD_M15);
   if(m == 240) return(PERIOD_H4);
   if(m == 1440) return(PERIOD_D1);
   if(m == 10080) return(PERIOD_W1);
   return(PERIOD_H1);
  }
string PatTfName(int m) { return(m >= 10080 ? "W1" : TfName(m)); }
// The candle of this broker for a time of the bot (0 = the running one), -1 = no candles yet
int PatBar(ENUM_TIMEFRAMES tf, long utc) { return(iBarShift(g_sym, tf, (datetime)(utc + UtcOffset()), false)); }
// The same for a top (top 1) or low (top 0): another broker's H4 / D1 candles can start at another hour, so the candle beside it may hold the swing
int PatSwing(ENUM_TIMEFRAMES tf, long utc, double v, int top)
  {
   int b = PatBar(tf, utc);
   if(b < 0 || top < 0) return(b);
   int    best = b;
   double d = MathAbs((top == 1 ? iHigh(g_sym, tf, b) : iLow(g_sym, tf, b)) - v);
   d -= 0.05 * (iHigh(g_sym, tf, b) - iLow(g_sym, tf, b));       // the same candle unless another one is clearly closer
   for(int j = b - 1; j <= b + 1; j += 2)
     {
      if(j < 0) continue;
      double x = top == 1 ? iHigh(g_sym, tf, j) : iLow(g_sym, tf, j);
      if(x > 0 && MathAbs(x - v) < d) { d = MathAbs(x - v); best = j; }
     }
   return(best);
  }
// The time of candle b; b below 0 = that many candles after the running one
datetime PatTime(ENUM_TIMEFRAMES tf, int b)
  {
   if(b >= 0) return(iTime(g_sym, tf, b));
   return(iTime(g_sym, tf, 0) + (-b) * PeriodSeconds(tf));
  }
// How the pattern stands on this broker's candles now
string PatState(Pat &p)
  {
   ENUM_TIMEFRAMES tf = PatTf(p.tf);
   for(int j = PatBar(tf, p.last) - 1; j >= 0; j--)
     {
      double hi = iHigh(g_sym, tf, j), lo = iLow(g_sym, tf, j), cl = iClose(g_sym, tf, j);
      if(hi <= 0 || lo <= 0) continue;
      if(p.state != "F" && (p.dir > 0 ? hi >= p.target : lo <= p.target)) return("TARGET HIT");
      if(j > 0 && (p.dir > 0 ? cl < p.stop : cl > p.stop)) return("FAILED");
     }
   return(p.state == "R" ? "RETEST CONFIRMED" : p.state == "C" ? "CONFIRMED" : "FORMING");
  }
void PatStyle(string n, color c, int width, ENUM_LINE_STYLE st, bool back)
  {
   ObjectSetInteger(g_pd, n, OBJPROP_COLOR, c);
   ObjectSetInteger(g_pd, n, OBJPROP_WIDTH, width);
   ObjectSetInteger(g_pd, n, OBJPROP_STYLE, st);
   ObjectSetInteger(g_pd, n, OBJPROP_BACK, back);
   ObjectSetInteger(g_pd, n, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(g_pd, n, OBJPROP_HIDDEN, true);
  }
void PatLine(string id, datetime t1, double v1, datetime t2, double v2, color c, int width, ENUM_LINE_STYLE st)
  {
   string n = PT + id;
   if(!ObjectCreate(g_pd, n, OBJ_TREND, 0, t1, v1, t2, v2)) return;
   ObjectSetInteger(g_pd, n, OBJPROP_RAY_RIGHT, false);
   PatStyle(n, c, width, st, false);
  }
void PatTri(string id, datetime t1, double v1, datetime t2, double v2, datetime t3, double v3, color c)
  {
   string n = PT + id;
   if(!ObjectCreate(g_pd, n, OBJ_TRIANGLE, 0, t1, v1, t2, v2, t3, v3)) return;
   ObjectSetInteger(g_pd, n, OBJPROP_FILL, true);
   PatStyle(n, c, 1, STYLE_SOLID, true);
  }
void PatWord(string id, datetime t, double v, string text, color c, int size, ENUM_ANCHOR_POINT anchor)
  {
   string n = PT + id;
   if(!ObjectCreate(g_pd, n, OBJ_TEXT, 0, t, v)) return;
   ObjectSetString(g_pd, n, OBJPROP_TEXT, text);
   ObjectSetString(g_pd, n, OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(g_pd, n, OBJPROP_FONTSIZE, size);
   ObjectSetInteger(g_pd, n, OBJPROP_ANCHOR, anchor);
   PatStyle(n, c, 1, STYLE_SOLID, false);
  }
void PatLabel(string id, int y, string text, color c, int size, string font, bool right)
  {
   string n = PT + id;
   if(!ObjectCreate(g_pd, n, OBJ_LABEL, 0, 0, 0)) return;
   ObjectSetInteger(g_pd, n, OBJPROP_CORNER, right ? CORNER_RIGHT_UPPER : CORNER_LEFT_UPPER);
   ObjectSetInteger(g_pd, n, OBJPROP_ANCHOR, right ? ANCHOR_RIGHT_UPPER : ANCHOR_LEFT_UPPER);
   ObjectSetInteger(g_pd, n, OBJPROP_XDISTANCE, 12);
   ObjectSetInteger(g_pd, n, OBJPROP_YDISTANCE, y);
   ObjectSetString(g_pd, n, OBJPROP_TEXT, text);
   ObjectSetString(g_pd, n, OBJPROP_FONT, font);
   ObjectSetInteger(g_pd, n, OBJPROP_FONTSIZE, size);
   PatStyle(n, c, 1, STYLE_SOLID, false);
  }
void PatBadge(string text, color c, color back, int y)
  {
   string n = PT + "BADGE";
   int    w = StringLen(text) * 9 + 24;
   if(!ObjectCreate(g_pd, n, OBJ_EDIT, 0, 0, 0)) return;
   ObjectSetInteger(g_pd, n, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
   ObjectSetInteger(g_pd, n, OBJPROP_XDISTANCE, w + 12);
   ObjectSetInteger(g_pd, n, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(g_pd, n, OBJPROP_XSIZE, w);
   ObjectSetInteger(g_pd, n, OBJPROP_YSIZE, 26);
   ObjectSetString(g_pd, n, OBJPROP_TEXT, text);
   ObjectSetString(g_pd, n, OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(g_pd, n, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(g_pd, n, OBJPROP_ALIGN, ALIGN_CENTER);
   ObjectSetInteger(g_pd, n, OBJPROP_READONLY, true);
   PatStyle(n, c, 1, STYLE_SOLID, false);
   ObjectSetInteger(g_pd, n, OBJPROP_BGCOLOR, back);
   ObjectSetInteger(g_pd, n, OBJPROP_BORDER_COLOR, back);
  }
// Is there room for a word (size 9) at candle b, price v? It is then kept for it
bool PatFree(int b, double v, int len, ENUM_ANCHOR_POINT an, double pxb, double pxv)
  {
   double w = len * 7.5 + 4, x = -b * pxb, y = v / pxv;
   bool   end = (an == ANCHOR_RIGHT_LOWER || an == ANCHOR_RIGHT_UPPER), up = (an == ANCHOR_LOWER || an == ANCHOR_RIGHT_LOWER);
   double x1 = end ? x - w : x - w / 2, x2 = x1 + w, y1 = up ? y : y - 14, y2 = y1 + 14;
   int    n = ArraySize(g_box);
   for(int i = 0; i < n; i += 4)
      if(x1 < g_box[i + 1] && g_box[i] < x2 && y1 < g_box[i + 3] && g_box[i + 2] < y2) return(false);
   ArrayResize(g_box, n + 4);
   g_box[n] = x1; g_box[n + 1] = x2; g_box[n + 2] = y1; g_box[n + 3] = y2;
   return(true);
  }
void PatKeep(double x1, double x2, double y1, double y2)
  {
   int n = ArraySize(g_box);
   ArrayResize(g_box, n + 4);
   g_box[n] = x1; g_box[n + 1] = x2; g_box[n + 2] = y1; g_box[n + 3] = y2;
  }
// A smooth circle as a small picture: it keeps its size on the screen when the chart is zoomed. dot = the small point where two lines meet
string PatRingImage(int r, bool dot)
  {
   string res = "::MEEGO_RING_" + IntegerToString(r) + (dot ? "D" : "R");
   if(StringFind(g_rings, res + ",") >= 0) return(res);
   int    n = 2 * r + 5;
   double c = (n - 1) / 2.0;
   uint   px[];
   ArrayResize(px, n * n);
   for(int y = 0; y < n; y++)
      for(int x = 0; x < n; x++)
        {
         double d = MathSqrt((x - c) * (x - c) + (y - c) * (y - c));
         double edge = MathMin(1.0, MathMax(0.0, (dot ? 1.0 : 1.3) + 0.5 - MathAbs(d - r))), body = MathMin(1.0, MathMax(0.0, r + 0.5 - d)) * (dot ? 1.0 : 0.32) * (1.0 - edge);
         double a = edge + body;
         if(a <= 0.004) { px[y * n + x] = 0; continue; }
         double er = dot ? 255 : 217, eg = dot ? 255 : 213, eb = dot ? 255 : 234, br = dot ? 15 : 168, bg = dot ? 17 : 85, bb = dot ? 21 : 15;
         uint   A = (uint)MathRound(a * 255), R = (uint)MathRound((er * edge + br * body) / a), G = (uint)MathRound((eg * edge + bg * body) / a), B = (uint)MathRound((eb * edge + bb * body) / a);
         px[y * n + x] = (A << 24) | (R << 16) | (G << 8) | B;
        }
   if(!ResourceCreate(res, px, n, n, 0, 0, 0, COLOR_FORMAT_ARGB_NORMALIZE)) { Print("MEEGO AI EA: circle picture failed, error ", GetLastError()); return(""); }
   g_rings += res + ",";
   return(res);
  }
void PatRing(string id, datetime t, double v, int r, bool dot)
  {
   string n = PT + id, img = PatRingImage(r, dot);
   if(StringLen(img) == 0 || !ObjectCreate(g_pd, n, OBJ_BITMAP, 0, t, v)) return;
   ObjectSetString(g_pd, n, OBJPROP_BMPFILE, img);
   ObjectSetInteger(g_pd, n, OBJPROP_ANCHOR, ANCHOR_CENTER);
   ObjectSetInteger(g_pd, n, OBJPROP_BACK, false);
   ObjectSetInteger(g_pd, n, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(g_pd, n, OBJPROP_HIDDEN, true);
  }
// Two points "t,v;t,v" as candle, price, candle, price; false = no candles yet
bool PatTwo(string txt, ENUM_TIMEFRAMES tf, double &out[])
  {
   string a[], f[], g[];
   ArrayResize(out, 4);
   if(StringSplit(txt, ';', a) < 2 || StringSplit(a[0], ',', f) < 2 || StringSplit(a[1], ',', g) < 2) return(false);
   out[0] = PatBar(tf, StringToInteger(f[0]));
   out[1] = StringToDouble(f[1]);
   out[2] = PatBar(tf, StringToInteger(g[0]));
   out[3] = StringToDouble(g[1]);
   return(out[0] >= 0 && out[2] >= 0);
  }
// The price of the line at candle b (below 0 = in the future)
double PatOn(double &q[], int b) { return(q[0] == q[2] ? q[1] : q[1] + (q[3] - q[1]) * (q[0] - b) / (q[0] - q[2])); }

// The window's look: the colours of the bot's picture
void PatLook()
  {
   ChartSetInteger(g_pc, CHART_MODE, CHART_CANDLES);
   ChartSetInteger(g_pc, CHART_FOREGROUND, false);
   ChartSetInteger(g_pc, CHART_COLOR_BACKGROUND, C'15,17,21');
   ChartSetInteger(g_pc, CHART_COLOR_FOREGROUND, C'124,132,146');
   ChartSetInteger(g_pc, CHART_COLOR_GRID, C'27,31,39');
   ChartSetInteger(g_pc, CHART_COLOR_CHART_UP, C'38,166,154');
   ChartSetInteger(g_pc, CHART_COLOR_CANDLE_BULL, C'38,166,154');
   ChartSetInteger(g_pc, CHART_COLOR_CHART_DOWN, C'239,83,80');
   ChartSetInteger(g_pc, CHART_COLOR_CANDLE_BEAR, C'239,83,80');
   ChartSetInteger(g_pc, CHART_COLOR_CHART_LINE, C'201,206,216');
   ChartSetInteger(g_pc, CHART_COLOR_BID, C'124,132,146');
   ChartSetInteger(g_pc, CHART_SHOW_VOLUMES, CHART_VOLUME_HIDE);
   ChartSetInteger(g_pc, CHART_SHOW_ONE_CLICK, false);
   ChartSetInteger(g_pc, CHART_SHOW_TRADE_LEVELS, false);
   ChartSetInteger(g_pc, CHART_SHOW_TRADE_HISTORY, false);      // a new chart shows the arrows of every old trade
   ChartSetInteger(g_pc, CHART_SHOW_OHLC, false);
   ChartSetInteger(g_pc, CHART_AUTOSCROLL, true);
   ChartSetInteger(g_pc, CHART_SHIFT, true);
  }
bool PatWindow(bool open, int tf)
  {
   if(g_pc > 0 && ObjectFind(g_pc, PT_OWN) >= 0) return(true);
   g_pc = 0;
   if(g_ptLooked && !open) return(false);
   g_ptLooked = true;
   for(long id = ChartFirst(); id >= 0; id = ChartNext(id))       // the window of before a restart
      if(id != ChartID() && ObjectFind(id, PT_OWN) >= 0) { g_pc = id; PatLook(); return(true); }
   if(!open) return(false);
   long nw = ChartOpen(g_sym, PatTf(tf));
   if(nw <= 0) { Print("MEEGO AI EA: the pattern window did not open, error ", GetLastError()); return(false); }
   g_pc = nw;
   PatLook();
   ObjectCreate(g_pc, PT_OWN, OBJ_LABEL, 0, 0, 0);
   ObjectSetString(g_pc, PT_OWN, OBJPROP_TEXT, " ");
   ObjectSetInteger(g_pc, PT_OWN, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(g_pc, PT_OWN, OBJPROP_HIDDEN, true);
   ChartSetInteger(0, CHART_BRING_TO_TOP, true);                 // the chart with the setup stays in front
   return(true);
  }
// Zoom and price range so the whole pattern, and its target when it is near enough, fits in the window
bool PatFit(Pat &p, int w)
  {
   ENUM_TIMEFRAMES tf = PatTf(p.tf);
   string a[], f[];
   if(StringSplit(p.path, ';', a) < 2 || StringSplit(a[0], ',', f) < 2) return(false);
   int first = PatBar(tf, StringToInteger(f[0])), have = Bars(g_sym, tf);
   if(first < 0 || have <= first) return(false);
   int bars = (int)MathMin(have, first + 1 + MathMax(8, MathRound(first * 0.15))), room = (int)MathRound(p.ahead * 1.25) + 2, s = 5;
   while(s > 0 && (bars + room) * (1 << s) > w) s--;
   double hi = 0, lo = 0;
   for(int j = 0; j < bars; j++)
     {
      double x = iHigh(g_sym, tf, j), y = iLow(g_sym, tf, j);
      if(x <= 0 || y <= 0) return(false);
      if(hi == 0 || x > hi) hi = x;
      if(lo == 0 || y < lo) lo = y;
     }
   if(MathMax(hi, p.target) - MathMin(lo, p.target) <= (hi - lo) * 1.7) { hi = MathMax(hi, p.target); lo = MathMin(lo, p.target); }
   double r = hi - lo;
   g_ptHi = hi + r * 0.26;                                       // room for the title
   g_ptLo = lo - r * 0.12;
   ChartSetInteger(g_pc, CHART_SCALE, s);
   ChartSetDouble(g_pc, CHART_SHIFT_SIZE, MathMin(50.0, MathMax(10.0, 100.0 * room * (1 << s) / w)));
   ChartSetInteger(g_pc, CHART_SCALEFIX, true);
   if(g_ptHi > ChartGetDouble(g_pc, CHART_FIXED_MIN)) { ChartSetDouble(g_pc, CHART_FIXED_MAX, g_ptHi); ChartSetDouble(g_pc, CHART_FIXED_MIN, g_ptLo); }
   else { ChartSetDouble(g_pc, CHART_FIXED_MIN, g_ptLo); ChartSetDouble(g_pc, CHART_FIXED_MAX, g_ptHi); }
   ChartNavigate(g_pc, CHART_END, 0);
   return(true);
  }
// here = on this chart: the user's own colours and zoom, the title on the right (the EA's text is on the left)
bool PatDraw(Pat &p, string state, string also, double hi, double lo, int w, int h, int scale, bool here)
  {
   ENUM_TIMEFRAMES tf = PatTf(p.tf);
   color  ink = p.dir > 0 ? C'52,211,166' : C'255,107,104', yellow = C'245,197,66', pale = C'217,213,234', white = clrWhite, bg = here ? (color)ChartGetInteger(g_pd, CHART_COLOR_BACKGROUND) : C'15,17,21';
   if((bg & 0xFF) + ((bg >> 8) & 0xFF) + ((bg >> 16) & 0xFF) > 450) { white = clrBlack; pale = clrDimGray; yellow = C'176,120,0'; }   // a light chart
   int    ahead = p.ahead;
   double shift = ChartGetInteger(g_pd, CHART_SHIFT) ? w * ChartGetDouble(g_pd, CHART_SHIFT_SIZE) / 100.0 : 0.0;   // the empty space on the right, in pixels
   if(here) ahead = (int)MathMax(4, MathMin(MathMax(ahead, MathCeil(125.0 / (1 << scale))), MathFloor(shift / (1 << scale)) - 2));
   string sub = (p.dir > 0 ? "bullish " : "bearish ") + p.type + " pattern - MEEGO AI";
   bool   low = false;                                           // the title at the bottom right
   double pxv = (hi - lo) / h, pxb = 1 << scale;                 // price per pixel, pixels per candle
   string a[], f[], q[];
   int    n = StringSplit(p.path, ';', a), m = StringSplit(p.rings, ';', q);
   int    b[], dot[], rb[], rt[];
   double v[], on[], rv[], neck[], side[];
   string word[];
   ArrayResize(b, n); ArrayResize(dot, n); ArrayResize(v, n); ArrayResize(on, n);
   ArrayResize(rb, m); ArrayResize(rt, m); ArrayResize(rv, m); ArrayResize(word, m);
   for(int i = 0; i < n; i++)
     {
      if(StringSplit(a[i], ',', f) < 5) return(false);
      v[i]   = StringToDouble(f[1]);
      on[i]  = StringToDouble(f[2]);
      dot[i] = (int)StringToInteger(f[4]);
      b[i]   = PatSwing(tf, StringToInteger(f[0]), v[i], (int)StringToInteger(f[3]));
      if(b[i] < 0) return(false);
     }
   for(int i = 0; i < m; i++)
     {
      if(StringSplit(q[i], ',', f) < 4) return(false);
      rv[i]   = StringToDouble(f[1]);
      rt[i]   = (int)StringToInteger(f[2]);
      word[i] = f[3];
      rb[i]   = PatSwing(tf, StringToInteger(f[0]), rv[i], rt[i]);
      if(rb[i] < 0) return(false);
     }
   if(!PatTwo(p.neck, tf, neck)) return(false);
   bool two = (StringLen(p.side) > 0);
   if(two && !PatTwo(p.side, tf, side)) return(false);
   bool live = (state != "TARGET HIT" && state != "FAILED");
   ObjectsDeleteAll(g_pd, PT);
   if(!here) ObjectsDeleteAll(g_pd, "autotrade");              // arrows of old trades already put there
   ArrayResize(g_box, 0);
   if(here)                                                      // the title goes where the target isn't, unless the last candles are in its way there
     {
      double tw = MathMax((StringLen(p.name) + 3) * 11.5, StringLen(sub) * 7.0) + 20, top = 1e9, bot = 1e9;
      int    cover = (int)MathMax(1, MathCeil((tw - shift) / pxb));
      for(int j = 0; j < cover; j++)
        {
         top = MathMin(top, (hi - iHigh(g_sym, tf, j)) / pxv);
         bot = MathMin(bot, (iLow(g_sym, tf, j) - lo) / pxv);
        }
      low = p.dir > 0 ? !(bot < 90 && top > bot) : (top < 105 && bot > top);
      if(low) PatKeep(shift - tw, shift, lo / pxv, lo / pxv + 84);
      else PatKeep(shift - tw, shift, hi / pxv - 102, hi / pxv);
      PatKeep(shift - w, shift - w + 420, hi / pxv - 100, hi / pxv);   // the EA's own text
     }

   // the inside, behind the candles
   if(p.fill == 1)
      for(int i = 0; i < n - 1; i++)
        {
         color    c = Mix(ink, bg, 0.15);
         datetime t1 = PatTime(tf, b[i]), t2 = PatTime(tf, b[i + 1]);
         double   d1 = v[i] - on[i], d2 = v[i + 1] - on[i + 1];
         string   k = IntegerToString(i);
         if(d1 * d2 >= 0)
           {
            PatTri("A" + k, t1, v[i], t2, v[i + 1], t1, on[i], c);
            PatTri("B" + k, t2, v[i + 1], t1, on[i], t2, on[i + 1], c);
            continue;
           }
         int      bx = (int)MathRound(b[i] + (b[i + 1] - b[i]) * d1 / (d1 - d2));   // the outline goes through the line here
         datetime tx = PatTime(tf, bx);
         double   vx = PatOn(neck, bx);
         PatTri("A" + k, t1, v[i], t1, on[i], tx, vx, c);
         PatTri("B" + k, t2, v[i + 1], t2, on[i + 1], tx, vx, c);
        }
   if(p.fill == 2 && two)
     {
      color    c = Mix(ink, bg, 0.12);
      datetime n0 = PatTime(tf, (int)neck[0]), s0 = PatTime(tf, (int)side[0]), s1 = PatTime(tf, (int)side[2]);
      double   e = PatOn(neck, (int)side[2]);
      PatTri("A", n0, neck[1], s0, side[1], s1, side[3], c);
      PatTri("B", n0, neck[1], s1, side[3], s1, e, c);
     }
   // the line that matters (and the other line), then the outline
   double now = PatOn(neck, 0), endv = PatOn(neck, -ahead);
   bool   done = here && !live;                                  // finished: on this chart the line ends at the last candle, clear of the title
   PatLine("NECK", PatTime(tf, (int)neck[0]), neck[1], PatTime(tf, done ? 0 : -ahead), done ? now : endv, yellow, 1, STYLE_DASH);
   if(two) PatLine("SIDE", PatTime(tf, (int)side[0]), side[1], PatTime(tf, (int)side[2]), side[3], yellow, 1, STYLE_DASH);
   for(int i = 0; i < n - 1; i++) PatLine("O" + IntegerToString(i), PatTime(tf, b[i]), v[i], PatTime(tf, b[i + 1]), v[i + 1], white, 2, STYLE_SOLID);
   if(StringFind(p.name, "SHOULDERS") >= 0 && m >= 3) PatLine("SH", PatTime(tf, rb[0]), rv[0], PatTime(tf, rb[2]), rv[2], pale, 1, STYLE_SOLID);
   // the circles, their names above or below every candle they cover
   double near = 1e9;
   for(int i = 0; i < m; i++)
      for(int j = i + 1; j < m; j++) near = MathMin(near, MathSqrt(MathPow((rb[i] - rb[j]) * pxb, 2) + MathPow((rv[i] - rv[j]) / pxv, 2)));
   int r = (int)MathRound(MathMax(8.0, MathMin(m > 0 && StringLen(word[0]) > 0 ? 21.0 : 14.0, near * 0.46)));
   for(int i = 0; i < n; i++) if(dot[i] == 1) PatRing("D" + IntegerToString(i), PatTime(tf, b[i]), v[i], 4, true);
   for(int i = 0; i < m; i++)
     {
      double sign = rt[i] == 1 ? 1.0 : -1.0;
      PatRing("R" + IntegerToString(i), PatTime(tf, rb[i]), rv[i] - sign * 0.3 * r * pxv, r, false);
      int at = ArraySize(g_box);
      ArrayResize(g_box, at + 4);                                // no word on a circle
      g_box[at] = -rb[i] * pxb - r - 1;
      g_box[at + 1] = -rb[i] * pxb + r + 1;
      g_box[at + 2] = rv[i] / pxv - sign * 0.3 * r - r - 1;
      g_box[at + 3] = rv[i] / pxv - sign * 0.3 * r + r + 1;
      if(StringLen(word[i]) == 0) continue;
      int    half = (int)MathCeil(StringLen(word[i]) * 4.5 / pxb);
      double x = rv[i] + sign * (0.7 * r + 3) * pxv;
      for(int j = (int)MathMax(0, rb[i] - half); j <= rb[i] + half; j++)
        {
         double z = rt[i] == 1 ? iHigh(g_sym, tf, j) : iLow(g_sym, tf, j);
         if(z > 0) x = rt[i] == 1 ? MathMax(x, z + 3 * pxv) : MathMin(x, z - 3 * pxv);
        }
      ENUM_ANCHOR_POINT wa = rt[i] == 1 ? ANCHOR_LOWER : ANCHOR_UPPER;
      int  wb = rb[i];
      bool fits = rt[i] == 1 ? x + 14 * pxv <= hi : x - 14 * pxv >= lo;
      bool ok = fits && PatFree(wb, x, StringLen(word[i]), wa, pxb, pxv);
      if(!ok && here)                                             // off the screen or no room: beside the circle, on the side with the most room
        {
         double y = fits ? rv[i] : (rt[i] == 1 ? hi - 16 * pxv : lo + 16 * pxv);
         double room[];
         ArrayResize(room, 2);
         int    step = (int)MathCeil((r + StringLen(word[i]) * 3.75 + 5) / pxb);
         for(int k = 0; k < 2; k++)
           {
            int c = rb[i] + (k == 0 ? step : -step);
            room[k] = 1e9;
            for(int j = (int)MathMax(0, c - half); j <= c + half; j++)
              {
               double z = rt[i] == 1 ? iHigh(g_sym, tf, j) : iLow(g_sym, tf, j);
               if(z > 0) room[k] = MathMin(room[k], rt[i] == 1 ? y - z : z - y);
              }
           }
         for(int k = 0; k < 2 && !ok; k++)
           {
            int d = (k == 0) == (room[0] >= room[1]) ? step : -step;
            wb = rb[i] + d;
            ok = PatFree(wb, y, StringLen(word[i]), wa, pxb, pxv);
           }
         x = y;
        }
      if(ok || !here) PatWord("W" + IntegerToString(i), PatTime(tf, wb), x, word[i], white, 9, wa);
     }
   // the break and the retest candle
   int bb = p.brk > 0 ? PatBar(tf, p.brk) : -1, bt = p.ret > 0 ? PatBar(tf, p.ret) : -1;
   for(int i = 0; i < 2; i++)
     {
      int j = i == 0 ? bb : bt;
      if(j < 0) continue;
      double x = (p.dir > 0 ? iLow(g_sym, tf, j) : iHigh(g_sym, tf, j)) - p.dir * 4 * pxv, y = x - p.dir * 15 * pxv;
      ENUM_ANCHOR_POINT an = p.dir > 0 ? ANCHOR_UPPER : ANCHOR_LOWER;
      if(i == 0 && bt >= 0 && (bb - bt) * pxb < 14) continue;     // the retest right beside it: one arrow
      if(!PatFree(j, x, 1, an, pxb, pxv) && here) continue;
      PatWord(i == 0 ? "BA" : "TA", PatTime(tf, j), x, ShortToString((ushort)(p.dir > 0 ? 0x25B2 : 0x25BC)), ink, 9, an);
      if(i == 0 && bt >= 0 && (bb - bt) * pxb < 62) continue;     // no room for both words
      int tries = 0;
      while(!PatFree(j, y, i == 0 ? 5 : 6, an, pxb, pxv) && tries++ < 25) y -= p.dir * 4 * pxv;   // clear of the circles and the other words
      if(here && (tries > 25 || y > hi - 14 * pxv || y < lo + 14 * pxv)) continue;
      PatWord(i == 0 ? "BT" : "TT", PatTime(tf, j), y, i == 0 ? "BREAK" : "RETEST", ink, 9, an);
     }
   // where price is heading: from the line to the target, dashed while the pattern is still forming
   double tv = MathMax(lo + (low && p.dir < 0 ? 110 * pxv : (hi - lo) * 0.05), MathMin(hi - (here ? (low ? 30 : 130) * pxv : (hi - lo) * 0.16), p.target));
   string tg = (state == "FORMING" ? "IF CONFIRMED " : "TARGET ") + DoubleToString(p.target, 2) + (state == "TARGET HIT" ? " HIT" : "");
   datetime te = PatTime(tf, -ahead);
   if(live)
     {
      string an = PT + "ARROW";
      if(ObjectCreate(g_pd, an, OBJ_ARROWED_LINE, 0, PatTime(tf, -1), now, te, tv)) PatStyle(an, ink, state == "FORMING" ? 1 : 3, state == "FORMING" ? STYLE_DASH : STYLE_SOLID, false);
     }
   double ty = tv + p.dir * 7 * pxv;
   ENUM_ANCHOR_POINT ta = p.dir > 0 ? ANCHOR_RIGHT_LOWER : ANCHOR_RIGHT_UPPER;
   bool   tok = PatFree(-ahead, ty, StringLen(tg), ta, pxb, pxv);
   for(int i = 1; i <= 20 && !tok; i++)                          // no room there: a little further, or a little nearer
     {
      double y = ty + ((i % 2 == 1) ? 1 : -1) * ((i + 1) / 2) * 6 * pxv;
      if(y > hi - 16 * pxv || y < lo + 16 * pxv || !PatFree(-ahead, y, StringLen(tg), ta, pxb, pxv)) continue;
      ty = y;
      tok = true;
     }
   if(state != "FAILED") PatWord("TG", te, ty, tg, ink, 9, p.dir > 0 ? ANCHOR_RIGHT_LOWER : ANCHOR_RIGHT_UPPER);
   for(int i = 0; i < 2 && !done; i++)                           // the line's price: on the side away from the target, else on the other side, else not at all
     {
      double y = endv + (i == 0 ? -p.dir : p.dir) * 4 * pxv;
      ENUM_ANCHOR_POINT an = y > endv ? ANCHOR_RIGHT_LOWER : ANCHOR_RIGHT_UPPER;
      if(y > hi - (here ? 110 : 66) * pxv || y < lo + 16 * pxv || !PatFree(-ahead, y, 7, an, pxb, pxv)) continue;
      PatWord("NV", te, y, DoubleToString(now, 2), yellow, 9, an);
      break;
     }
   // the name, the timeframe and how it stands
   if(here)
     {
      PatLabel("N1", low ? h - 80 : 28, p.name + " " + PatTfName(p.tf), white, 14, "Arial Bold", true);
      PatLabel("N2", low ? h - 55 : 53, sub, white, 9, "Arial", true);
     }
   else
     {
      sub = "XAUUSD " + PatTfName(p.tf) + " - " + sub;
      string bgn = PT + "N0";
      if(ObjectCreate(g_pd, bgn, OBJ_RECTANGLE_LABEL, 0, 0, 0))   // a plain field behind the title: older candles don't run through it
        {
         ObjectSetInteger(g_pd, bgn, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(g_pd, bgn, OBJPROP_XDISTANCE, 6);
         ObjectSetInteger(g_pd, bgn, OBJPROP_YDISTANCE, 16);
         ObjectSetInteger(g_pd, bgn, OBJPROP_XSIZE, (int)MathMax(StringLen(p.name) * 15, StringLen(sub) * 6.2) + 14);
         ObjectSetInteger(g_pd, bgn, OBJPROP_YSIZE, StringLen(also) > 0 ? 68 : 52);
         ObjectSetInteger(g_pd, bgn, OBJPROP_BGCOLOR, bg);
         ObjectSetInteger(g_pd, bgn, OBJPROP_BORDER_TYPE, BORDER_FLAT);
         PatStyle(bgn, bg, 1, STYLE_SOLID, false);
        }
      PatLabel("N1", 20, p.name, clrWhite, 16, "Arial Bold", false);
      PatLabel("N2", 48, sub, C'201,206,216', 9, "Arial", false);
      if(StringLen(also) > 0) PatLabel("N3", 66, "Also: " + also, C'124,132,146', 8, "Arial", false);
     }
   int by = here ? (low ? h - 36 : 72) : 20;
   if(state == "FORMING") PatBadge(state, C'245,197,66', C'42,47,58', by);
   else if(state == "FAILED") PatBadge(state, C'201,206,216', C'42,47,58', by);
   else PatBadge(state, C'15,17,21', state == "TARGET HIT" ? C'52,211,166' : ink, by);
   ChartRedraw(g_pd);
   return(true);
  }
// The pattern this chart shows itself, or -1: it is on this chart's timeframe, and the setup drawn here (if any) is squeezed too small to read
int PatHere()
  {
   int k = -1;
   if(_Symbol != g_sym) return(-1);
   for(int i = 0; i < ArraySize(g_pat); i++) if(PatTf(g_pat[i].tf) == _Period) k = i;
   int best = (k >= 0 && InpDrawPlan) ? NewestSig() : -1;
   if(best < 0) return(k);
   double h = (double)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS), hi = ChartGetDouble(0, CHART_PRICE_MAX), lo = ChartGetDouble(0, CHART_PRICE_MIN);
   if(h <= 0 || hi <= lo) return(-1);
   double far = g_sigs[best].tp3 > 0 ? g_sigs[best].tp3 : g_sigs[best].tp1;
   return(MathAbs(far - g_sigs[best].sl) / (hi - lo) * h < (g_here ? 110 : 90) ? k : -1);
  }
// How many candles the pattern needs on the screen; -1 = no candles yet
int PatNeed(Pat &p)
  {
   string a[], f[];
   if(StringSplit(p.path, ';', a) < 2 || StringSplit(a[0], ',', f) < 2) return(-1);
   int first = PatBar(PatTf(p.tf), StringToInteger(f[0]));
   return(first < 0 || Bars(g_sym, PatTf(p.tf)) <= first ? -1 : first + 6);
  }
void PatZoomBack()
  {
   if(g_zoomWas >= 0 && ChartGetInteger(0, CHART_SCALE) == g_zoomSet) ChartSetInteger(0, CHART_SCALE, g_zoomWas);   // not when the user zoomed since
   g_zoomWas = -1;
  }
void PatOnThisChart()
  {
   int  k = PatHere();
   bool here = (k >= 0);
   if(here != g_here)
     {
      g_here = here;
      g_hereSig = "";
      g_hereFit = "";
      if(!here) { ObjectsDeleteAll(0, PT); PatZoomBack(); }
      DrawZones();                                               // they draw nothing while a pattern is here, and come back after it
      DrawPlans();
      DrawMap();
     }
   if(!here) return;
   int w = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS), h = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS), scale = (int)ChartGetInteger(0, CHART_SCALE), need = PatNeed(g_pat[k]);
   if(w < 100 || h < 100 || need < 0) return;
   if(g_hereFit != g_pat[k].line)                                // further out when the pattern's start is off the screen, never closer in
     {
      double room = w * (ChartGetInteger(0, CHART_SHIFT) ? 1.0 - ChartGetDouble(0, CHART_SHIFT_SIZE) / 100.0 : 1.0);
      int    s = scale;
      while(s > 0 && need * (1 << s) > room) s--;
      if(s != scale)
        {
         if(g_zoomWas < 0) g_zoomWas = scale;
         g_zoomSet = s;
         ChartSetInteger(0, CHART_SCALE, s);
         ChartRedraw(0);
         scale = s;
        }
      g_hereFit = g_pat[k].line;
     }
   double hi = ChartGetDouble(0, CHART_PRICE_MAX), lo = ChartGetDouble(0, CHART_PRICE_MIN);
   if(hi <= lo) return;
   string state = PatState(g_pat[k]), sig = g_pat[k].line + state + "|" + IntegerToString((long)iTime(g_sym, PatTf(g_pat[k].tf), 0)) + "|" + IntegerToString(w) + "|" + IntegerToString(h) + "|" + IntegerToString(scale) + "|"
          + DoubleToString(hi, 2) + "|" + DoubleToString(lo, 2) + "|" + DoubleToString(ChartGetDouble(0, CHART_SHIFT_SIZE), 1) + IntegerToString(ChartGetInteger(0, CHART_SHIFT));
   if(sig == g_hereSig) return;
   g_pd = 0;
   if(!PatDraw(g_pat[k], state, "", hi, lo, w, h, scale, true)) return;
   g_hereSig = sig;
   PatSaid(g_pat[k], state, "this chart");
  }
void PatSaid(Pat &p, string state, string where)
  {
   string t = p.line + state + where + ",";
   if(StringFind(g_ptSaid, t) >= 0) return;
   g_ptSaid += t;
   Print("MEEGO AI EA: pattern drawn on ", where, ": ", p.name, " ", PatTfName(p.tf), " ", state);
  }
// Every 2 seconds and after every check of the feed. Draws only when something changed
void DrawPattern()
  {
   g_ptAt = GetTickCount64();
   if(!InpDrawPattern || MQLInfoInteger(MQL_TESTER)) return;
   PatOnThisChart();
   int nw = -1, n = ArraySize(g_pat);
   for(int i = 0; i < n; i++) if(nw < 0 || g_pat[i].at > g_pat[nw].at || (g_pat[i].at == g_pat[nw].at && g_pat[i].tf > g_pat[nw].tf)) nw = i;
   bool fresh = (nw >= 0 && (!GlobalVariableCheck("MEEGO_PTN") || (double)g_pat[nw].at > GlobalVariableGet("MEEGO_PTN")));
   bool shown = (nw >= 0 && g_here && PatTf(g_pat[nw].tf) == _Period);              // already on this chart: no second window for it
   if(fresh) GlobalVariableSet("MEEGO_PTN", (double)g_pat[nw].at);
   bool open = PatWindow(fresh && !shown, nw >= 0 ? g_pat[nw].tf : 60);
   if(open && StringLen(ChartGetString(g_pc, CHART_EXPERT_NAME)) > 0)   // a template put an EA in the new window: never two of them (a chart without an EA answers NULL, and NULL != "" is true)
     {
      Print("MEEGO AI EA: closed the pattern window, your default template starts an EA in every new chart");
      ChartClose(g_pc);
      g_pc = 0;
      open = false;
     }
   if(open) PatInWindow(nw, fresh);
   g_ptHead = "";
   if(nw < 0) return;
   ENUM_TIMEFRAMES tf = PatTf(g_pat[nw].tf);
   g_ptHead = "\nPATTERN: " + g_pat[nw].name + " " + PatTfName(g_pat[nw].tf) + " " + PatState(g_pat[nw]) + " | target " + DoubleToString(g_pat[nw].target, 2);
   if(shown) return;
   if(open && ChartPeriod(g_pc) == tf) g_ptHead += " | drawn in the other tab: " + g_sym + "," + (tf == PERIOD_D1 ? "Daily" : tf == PERIOD_W1 ? "Weekly" : PatTfName(g_pat[nw].tf));
   else if(tf != _Period) g_ptHead += " | change this chart to " + PatTfName(g_pat[nw].tf) + " to see it";
  }
void PatInWindow(int nw, bool fresh)
  {
   int n = ArraySize(g_pat);
   if(fresh)
     {
      if(ChartSymbol(g_pc) != g_sym || ChartPeriod(g_pc) != PatTf(g_pat[nw].tf)) ChartSetSymbolPeriod(g_pc, g_sym, PatTf(g_pat[nw].tf));
      g_ptSig = "";
      g_ptFit = "";
     }
   ENUM_TIMEFRAMES tf = ChartPeriod(g_pc);
   int    k = -1, more = 0;
   string also = "";
   for(int i = 0; i < n; i++)
     {
      if(PatTf(g_pat[i].tf) == tf && ChartSymbol(g_pc) == g_sym) k = i;
      else if(more++ < 3) also += (StringLen(also) == 0 ? "" : ", ") + PatTfName(g_pat[i].tf) + " " + g_pat[i].name;
     }
   if(k < 0)
     {
      if(g_ptSig != "none") { ObjectsDeleteAll(g_pc, PT); ChartSetInteger(g_pc, CHART_SCALEFIX, false); ChartRedraw(g_pc); }
      g_ptSig = "none";
      g_ptFit = "";
      return;
     }
   int    w = (int)ChartGetInteger(g_pc, CHART_WIDTH_IN_PIXELS), h = (int)ChartGetInteger(g_pc, CHART_HEIGHT_IN_PIXELS);
   double bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   if(w < 100) w = 900;
   if(h < 100) h = 500;
   string fit = g_pat[k].line + "|" + IntegerToString(w);
   if(fit != g_ptFit || (bid > 0 && (bid > g_ptHi || bid < g_ptLo)))
     {
      if(!PatFit(g_pat[k], w)) return;                           // the candles are still loading: again in 2 seconds
      g_ptFit = fit;
     }
   bool   fixed = (bool)ChartGetInteger(g_pc, CHART_SCALEFIX);
   double hi = ChartGetDouble(g_pc, fixed ? CHART_FIXED_MAX : CHART_PRICE_MAX), lo = ChartGetDouble(g_pc, fixed ? CHART_FIXED_MIN : CHART_PRICE_MIN);
   if(hi <= lo) { hi = g_ptHi; lo = g_ptLo; }
   int    scale = (int)ChartGetInteger(g_pc, CHART_SCALE);
   string state = PatState(g_pat[k]), sig = fit + "|" + state + "|" + also + "|" + IntegerToString((long)iTime(g_sym, tf, 0)) + "|" + IntegerToString(h) + "|" + IntegerToString(scale) + "|" + DoubleToString(hi, 2) + "|" + DoubleToString(lo, 2);
   if(sig == g_ptSig) return;
   g_pd = g_pc;
   if(!PatDraw(g_pat[k], state, also, hi, lo, w, h, scale, false)) return;
   g_ptSig = sig;
   PatSaid(g_pat[k], state, "its own tab");
  }

string TfName(int m) { return(m >= 1440 ? "D1" : m >= 60 ? "H" + IntegerToString(m / 60) : "M" + IntegerToString(m)); }
// The bot's zone map: S&D zones as faint boxes, SNR levels as dotted lines (red above price = resistance, blue below = support)
void DrawMap()
  {
   ObjectsDeleteAll(0, "MEEGO_M_");
   if(_Symbol != g_sym || g_here) return;
   long   off = (long)MathRound(((double)TimeTradeServer() - (double)TimeGMT()) / 1800.0) * 1800;
   double bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   color  bg  = (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND);
   double k   = MathMax(10, MathMin(100, InpZoneShade)) / 100.0 * 0.6;
   if(InpMapZones)
      for(int i = 0; i < ArraySize(g_mz); i++)
        {
         string nm = "MEEGO_M_Z" + IntegerToString(i), t = "S&D " + TfName(g_mz[i].tf) + (g_mz[i].dir > 0 ? " demand " : " supply ") + DoubleToString(g_mz[i].lo, 2) + " - " + DoubleToString(g_mz[i].hi, 2);
         datetime t1 = (datetime)(g_mz[i].t / 1000 + off), t2 = BoxEnd();
         ObjectCreate(0, nm, OBJ_RECTANGLE, 0, t1, g_mz[i].hi, t2, g_mz[i].lo);
         ObjectSetInteger(0, nm, OBJPROP_FILL, true);
         ObjectSetInteger(0, nm, OBJPROP_BACK, true);
         ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nm, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, nm, OBJPROP_COLOR, Mix(g_mz[i].dir > 0 ? clrMediumSeaGreen : clrTomato, bg, k));
         ObjectSetString(0, nm, OBJPROP_TOOLTIP, t);
         ZoneName("MEEGO_M_T" + IntegerToString(i), "MEEGO_M_F" + IntegerToString(i), t1, g_mz[i].lo, g_mz[i].hi, g_mz[i].dir > 0 ? clrMediumSeaGreen : clrTomato,
                  TfName(g_mz[i].tf) + (g_mz[i].dir > 0 ? " DEMAND ZONE" : " SUPPLY ZONE"), g_mz[i].dir > 0, 0);
        }
   if(InpMapLevels)
      for(int i = 0; i < ArraySize(g_ml); i++)
        {
         bool   res = (bid > 0 && g_ml[i].v > bid);
         color  c = res ? clrRed : clrDodgerBlue;
         string nm = "MEEGO_M_L" + IntegerToString(i), t = "SNR " + TfName(g_ml[i].tf) + (res ? " resistance " : " support ") + DoubleToString(g_ml[i].v, 2) + " (" + IntegerToString(g_ml[i].n) + "x)";
         // a full-width horizontal line: its price shows on the price scale, the hover text says what it is
         ObjectCreate(0, nm, OBJ_HLINE, 0, 0, g_ml[i].v);
         ObjectSetInteger(0, nm, OBJPROP_COLOR, c);
         ObjectSetInteger(0, nm, OBJPROP_STYLE, STYLE_DASH);
         ObjectSetInteger(0, nm, OBJPROP_WIDTH, g_ml[i].tf >= 60 ? 2 : 1);
         ObjectSetInteger(0, nm, OBJPROP_BACK, true);
         ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nm, OBJPROP_HIDDEN, true);
         ObjectSetString(0, nm, OBJPROP_TEXT, TfName(g_ml[i].tf) + (res ? " R" : " S"));
         ObjectSetString(0, nm, OBJPROP_TOOLTIP, t);
        }
   ChartRedraw();
  }

// May a zone signal be entered now? 1 = yes, 0 = wait, -1 = never (the move is over)
int ZoneState(Sig &s)
  {
   double ask = SymbolInfoDouble(g_sym, SYMBOL_ASK), bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   double p = s.dir > 0 ? ask : bid, tol = InpZoneTolPips * PIP;
   if(p <= 0) return(0);
   if(s.tpHit > 0 || (s.sl - p) * s.dir >= 0 || (p - s.tp1) * s.dir >= 0) return(-1);          // TP1 or SL already reached
   if(s.lifeH > 0 && (double)TimeGMT() - s.time / 1000.0 > s.lifeH * 3600.0) return(-1);
   // the zone, stretched to the signal's entry when the bot entered just outside it
   double lo = MathMin(s.zLo, s.entry) - tol, hi = MathMax(s.zHi, s.entry) + tol;
   return(p >= lo && p <= hi ? 1 : 0);
  }

// When the zone stopped being valid (server time, 0 = still valid): a finished candle closed beyond its far edge after the signal.
// Candles: M5 for Scalping, H1 for Swing, M15 for the rest.
datetime ZoneBroken(Sig &s)
  {
   if(!HasZone(s)) return(0);
   if(GlobalVariableCheck(GvBroken(s.id8))) return((datetime)GlobalVariableGet(GvBroken(s.id8)));
   ENUM_TIMEFRAMES tf = s.kind == "Scalping" ? PERIOD_M5 : s.kind == "Swing" ? PERIOD_H1 : PERIOD_M15;
   long off = (long)MathRound(((double)TimeTradeServer() - (double)TimeGMT()) / 1800.0) * 1800;   // server clock - UTC
   datetime from = (datetime)(s.time / 1000 + off), now = TimeTradeServer();
   double far = s.dir > 0 ? MathMin(s.zLo, s.entry) : MathMax(s.zHi, s.entry);   // the zone, stretched to the entry when the bot entered just outside it
   MqlRates r[];
   int n = CopyRates(g_sym, tf, from, now, r), sec = PeriodSeconds(tf);
   for(int i = 0; i < n; i++)
     {
      if(r[i].time < from || r[i].time + sec > now) continue;          // before the signal, or not finished yet
      if((r[i].close - far) * s.dir < 0)
        {
         datetime at = r[i].time + sec;
         GlobalVariableSet(GvBroken(s.id8), (double)at);
         Print("MEEGO AI EA: ", s.kind, " ", (s.dir > 0 ? "demand" : "supply"), " zone ", DoubleToString(s.zLo, 2), "-", DoubleToString(s.zHi, 2), " of ", s.id8,
               " is no longer valid since ", TimeToString(at, TIME_DATE | TIME_MINUTES), " (", EnumToString(tf), " closed ", (s.dir > 0 ? "below" : "above"), " it): box removed, no new entry");
         return(at);
        }
     }
   return(0);
  }
// Zone still worth showing: not broken, TP1 not reached, SL not reached, time not up
bool ZoneValid(Sig &s)
  {
   if(ZoneBroken(s) > 0 || s.tpHit > 0) return(false);
   if(s.lifeH > 0 && (double)TimeGMT() - s.time / 1000.0 > s.lifeH * 3600.0) return(false);
   double p = s.dir > 0 ? SymbolInfoDouble(g_sym, SYMBOL_BID) : SymbolInfoDouble(g_sym, SYMBOL_ASK);
   return(p <= 0 || (p - s.sl) * s.dir > 0);
  }

// Instant zone signals: one more layer at market each time the price is InpLayerStepPips deeper than the last layer, while still in the zone
void AddLayers()
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED) || Quiet()) return;
   int dg = (int)SymbolInfoInteger(g_sym, SYMBOL_DIGITS);
   for(int i = 0; i < ArraySize(g_sigs); i++)
     {
      Sig s = g_sigs[i];
      if(s.status != "running" || !GlobalVariableCheck(GvLay(s.id8, "N"))) continue;
      int n = (int)GlobalVariableGet(GvLay(s.id8, "N")), m = (int)GlobalVariableGet(GvLay(s.id8, "M"));
      if(n >= m || !ZoneValid(s)) continue;
      ulong tk[];
      if(Tickets(s.id8, tk) == 0) continue;                                   // nothing open any more
      double p = s.dir > 0 ? SymbolInfoDouble(g_sym, SYMBOL_ASK) : SymbolInfoDouble(g_sym, SYMBOL_BID);
      double last = GlobalVariableGet(GvLay(s.id8, "P")), far = s.dir > 0 ? MathMin(s.zLo, s.entry) : MathMax(s.zHi, s.entry);
      if(p <= 0 || (last - p) * s.dir < InpLayerStepPips * PIP) continue;      // not deep enough yet
      if((p - far) * s.dir < 0) continue;                                     // out of the zone
      if((p - s.sl) * s.dir < InpMinSLPips * PIP) continue;                   // too close to the SL
      int k = n % 3;
      double tp = (s.tp2 > 0 && s.tp3 > 0) ? (k == 0 ? s.tp1 : k == 1 ? s.tp2 : s.tp3) : s.tp1;
      if((tp - p) * s.dir <= 0) continue;
      double lot = GlobalVariableGet(GvLay(s.id8, "Q")), sl = NormalizeDouble(s.sl, dg);
      string c = Tag(s.id8, n + 1);
      bool r = s.dir > 0 ? trade.Buy(lot, g_sym, 0, sl, NormalizeDouble(tp, dg), c) : trade.Sell(lot, g_sym, 0, sl, NormalizeDouble(tp, dg), c);
      if(r && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL))
        {
         GlobalVariableSet(GvLay(s.id8, "N"), n + 1);
         GlobalVariableSet(GvLay(s.id8, "P"), p);
         Print("MEEGO AI EA: layer ", n + 1, " of ", m, " for ", s.id8, " at ", DoubleToString(p, dg), " (", DoubleToString(InpLayerStepPips, 0), " pips deeper)");
        }
      else
        {
         GlobalVariableSet(GvLay(s.id8, "N"), m);                             // stop trying for this signal
         Print("MEEGO AI EA: layer ", n + 1, " failed for ", s.id8, ": ", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
        }
     }
  }

// Is gold trading? Seen from the broker's prices, not from a clock: no new price for 2 minutes = closed (night break, weekend, holiday)
void WatchTick()
  {
   MqlTick k;
   if(!SymbolInfoTick(g_sym, k) || k.time_msc == g_tickMs) return;
   if(g_tickMs != 0) g_tickAt = GetTickCount64();      // the first one after the start can be Friday's last price
   g_tickMs = k.time_msc;
  }
bool Quiet() { return(g_tickAt == 0 || GetTickCount64() - g_tickAt > 120000); }
// After a try that opened nothing: again in 20 seconds; market closed 2 minutes; not enough money 15 minutes, sooner when there is clearly more free margin
void Hold(Sig &s)
  {
   int wait = g_failRc == TRADE_RETCODE_NO_MONEY ? 900 : g_failRc == TRADE_RETCODE_MARKET_CLOSED ? 120 : 20;
   GlobalVariableSet("MEEGO_T_" + s.id8, (double)TimeLocal() + wait);
   if(g_failRc == TRADE_RETCODE_NO_MONEY)
     {
      GlobalVariableSet("MEEGO_F_" + s.id8, AccountInfoDouble(ACCOUNT_MARGIN_FREE));
      Print("MEEGO AI EA: not enough money for ", s.id8, ", next try in 15 minutes");
     }
   else GlobalVariableDel("MEEGO_F_" + s.id8);
  }
// Algo trading on, gold is open, and no pause after a refused order
bool TradeOk(Sig &s)
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED) || Quiet()) return(false);
   if(!GlobalVariableCheck("MEEGO_T_" + s.id8) || (double)TimeLocal() >= GlobalVariableGet("MEEGO_T_" + s.id8)) return(true);
   return(GlobalVariableCheck("MEEGO_F_" + s.id8) && AccountInfoDouble(ACCOUNT_MARGIN_FREE) > 1.2 * GlobalVariableGet("MEEGO_F_" + s.id8));
  }
//+------------------------------------------------------------------+
// 1.46: forex (EURUSD, GBPUSD, USDJPY) and crypto (BTCUSD, ETHUSD) signals. Both are OFF until switched on in the Inputs.
// Kept apart from gold: own list (g_oth), own lots and limits, own order object. Nothing about the gold trades changes.
// As tested for the bot: a third of the lot at TP1 / TP2 / TP3, SL to the entry after TP1, to TP1 after TP2.
// No "close half at +100 pips" here: a pip is something else on every pair.
#define O_AGE    1800     // seconds: an older signal is not copied
#define O_FAR    0.5      // price further from the signal's entry than this part of the risk: wait
#define O_SPREAD 0.2      // spread wider than this part of the risk (just after the daily close): wait
int  OtherBase(string sym) { for(int i = 0; i < 5; i++) if(sym == O_BASE[i]) return(i); return(-1); }
bool OtherOn(int i)        { return(i < 3 ? InpForex : InpCrypto); }
double OtherPip(int i)     { return(i == 2 ? 0.01 : i < 2 ? 0.0001 : 1.0); }
int  OtherDigits(int i)    { return(i == 2 ? 3 : i < 2 ? 5 : 2); }
bool LetterOrDigit(ushort c) { return((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')); }
// Is this one of the broker's forex / coin symbols the EA trades? (gold's own code leaves those positions alone)
bool IsOther(string sym)
  {
   string names = "," + InpOtherNames + ",";
   StringReplace(names, " ", "");
   if(StringFind(names, "=" + sym + ",") >= 0) return(true);
   for(int i = 0; i < 5; i++) if(StringFind(sym, O_BASE[i]) >= 0) return(true);
   return(false);
  }
// The broker's name: from the Inputs, else EURUSD with the same ending as the gold symbol (.m), else plain, else another ending or a sign in front (#BTCUSD)
string OtherSym(int i)
  {
   if(StringLen(g_osym[i]) > 0) return(g_osym[i]);
   if(g_olook[i] > 0 && GetTickCount64() - g_olook[i] < 300000) return("");   // not found: look again in 5 minutes
   g_olook[i] = GetTickCount64();
   string own[], kv[], names = InpOtherNames, best = "", suf = "";
   if(StringFind(g_sym, "XAUUSD") == 0 && StringLen(g_sym) > 6) suf = StringSubstr(g_sym, 6);
   StringReplace(names, " ", "");
   int n = StringSplit(names, ',', own), top = 0;
   for(int k = 0; k < n; k++)
      if(StringSplit(own[k], '=', kv) == 2 && kv[0] == O_BASE[i] && SymbolSelect(kv[1], true)) { g_osym[i] = kv[1]; return(kv[1]); }
   for(int k = 0; k < SymbolsTotal(false); k++)
     {
      string s = SymbolName(k, false);
      int    at = StringFind(s, O_BASE[i]), r = 0, len = StringLen(s) - at - 6;
      if(at < 0 || at > 1) continue;
      if(at == 1 && LetterOrDigit(StringGetCharacter(s, 0))) continue;
      if(SymbolInfoInteger(s, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL) continue;
      if(len == 0) r = StringLen(suf) == 0 ? 3 : 2;
      else
        {
         ushort c = StringGetCharacter(s, at + 6);
         if(StringLen(suf) > 0 && StringSubstr(s, at + 6) == suf) r = 3;
         else if(!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) r = 1;  // BTCUSDT and EURUSD247 are other products
        }
      if(r > top || (r == top && r > 0 && StringLen(s) < StringLen(best))) { top = r; best = s; }
     }
   if(top == 0 || !SymbolSelect(best, true))
     {
      Print("MEEGO AI EA: no ", O_BASE[i], " symbol found at this broker. Type its name in the Inputs, for example ", O_BASE[i], "=", O_BASE[i], ".x");
      return("");
     }
   g_osym[i] = best;
   Print("MEEGO AI EA: ", O_BASE[i], " is ", best, " here");
   return(best);
  }
// The live price; false when there is none for 2 minutes (closed)
bool OtherTick(string sy, MqlTick &k)
  {
   if(!SymbolInfoTick(sy, k) || k.bid <= 0 || k.ask <= 0) return(false);
   return((long)TimeTradeServer() - (long)k.time <= 120);
  }
// What 1 lot loses at the SL, in the account's money (0 = unknown)
double OtherLoss(string sy, int dir, double open, double sl)
  {
   double p = 0;
   if(!OrderCalcProfit(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, sy, 1.0, open, sl, p)) return(0);
   return(p < 0 ? -p : 0);
  }
// How many layers fit (3, 2, 1) so that the full SL loses at most maxPct % of the money. 0 = even one layer is too much
int OtherLayers(int want, double lot, double loss1, double money, double maxPct)
  {
   if(loss1 <= 0 || money <= 0) return(0);
   for(int n = want; n >= 1; n--) if(n * lot * loss1 <= money * maxPct / 100.0 + 0.000001) return(n);
   return(0);
  }
double StepLot(double v, double step) { return(step > 0 ? NormalizeDouble(MathFloor(v / step + 0.000001) * step, 4) : v); }
// Where the SL belongs, as a price distance in profit from the open (-1 = leave it). hit = TPs reached
double OtherLock(int hit, double gain, double t1, double t2)
  {
   if(t1 <= 0) return(-1);
   if(hit >= 2 || (t2 > 0 && gain >= t2)) return(t1);
   if(hit >= 1 || gain >= t1) return(0);
   return(-1);
  }
// The reason a signal is not in trade, one per signal: on the chart, and in the log when it changes (at most once a minute)
int NoteIndex(string id8) { for(int n = 0; n < ArraySize(g_note); n++) if(g_note[n].id8 == id8) return(n); return(-1); }
void OtherNote(int i, string id8, string why)
  {
   int  n = NoteIndex(id8);
   bool same = (n >= 0 && g_note[n].why == why);
   if(n < 0)
     {
      n = ArraySize(g_note);
      ArrayResize(g_note, n + 1);
      g_note[n].id8 = id8;
      g_note[n].said = 0;
     }
   g_note[n].why = why;
   if(same || (g_note[n].said > 0 && GetTickCount64() - g_note[n].said < 60000)) return;
   g_note[n].said = GetTickCount64();
   Print("MEEGO AI EA: ", O_BASE[i], " ", id8, " ", why);
  }
// How many forex / crypto signals have open positions
int OtherOpen()
  {
   string seen = "";
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || !IsOther(PositionGetString(POSITION_SYMBOL))) continue;
      string id = IdOf(PositionGetString(POSITION_COMMENT));
      if(StringLen(id) == 0 || StringFind(seen, id) >= 0) continue;
      seen += id + ",";
      c++;
     }
   return(c);
  }
// 1 = opened, 0 = not now (try again), -1 = never
int OpenOther(Sig &s, int i)
  {
   string  sy = OtherSym(i);
   MqlTick k;
   if(StringLen(sy) == 0) { OtherNote(i, s.id8, "this broker has no such symbol"); return(0); }
   if(!OtherTick(sy, k))  { OtherNote(i, s.id8, "no live price, waiting"); return(0); }
   int    dg = (int)SymbolInfoInteger(sy, SYMBOL_DIGITS);
   double pt = SymbolInfoDouble(sy, SYMBOL_POINT), mkt = s.dir > 0 ? k.ask : k.bid, mid = (k.ask + k.bid) / 2, risk = MathAbs(s.entry - s.sl), delta = mkt - s.entry;
   if(risk <= 0 || pt <= 0) return(-1);
   if(MathAbs(mid - s.entry) > O_FAR * risk)   { OtherNote(i, s.id8, "price is too far from the entry, waiting"); return(0); }
   if(k.ask - k.bid > O_SPREAD * risk)         { OtherNote(i, s.id8, "the spread is too wide, waiting"); return(0); }
   // the same distances as the signal, from this broker's price
   double sl = NormalizeDouble(s.sl + delta, dg), loss1 = OtherLoss(sy, s.dir, mkt, sl);
   double minL = SymbolInfoDouble(sy, SYMBOL_VOLUME_MIN), step = SymbolInfoDouble(sy, SYMBOL_VOLUME_STEP), money = MathMin(AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
   if(loss1 <= 0 || minL <= 0)                 { OtherNote(i, s.id8, "the lot value is not known yet, waiting"); return(0); }
   int    want = g_hedging ? (int)MathMax(1, MathMin(3, InpLayers)) : 1;
   double lot = 0, pct = MathMax(0.1, MathMin(100, InpOtherMaxRisk));
   if(InpOtherLot > 0) lot = MathMax(minL, StepLot(MathMin(InpOtherLot, InpMaxLot / want), step));
   else
     {
      double total = MathMin(money * InpRiskPct / 100.0 / loss1, InpMaxLot);
      want = (int)MathMax(1, MathMin(want, MathFloor(total / minL + 0.000001)));
      lot = MathMax(minL, StepLot(total / want, step));
     }
   int    n = OtherLayers(want, lot, loss1, money, pct);
   string cur = " " + AccountInfoString(ACCOUNT_CURRENCY);
   if(n == 0)
     {
      OtherNote(i, s.id8, "skipped: " + DoubleToString(lot, 2) + " lot loses " + DoubleToString(lot * loss1, 2) + cur + " at the SL, more than " + DoubleToString(pct, 0) + "% of " + DoubleToString(money, 2) + cur);
      return(-1);
     }
   otrade.SetTypeFillingBySymbol(sy);
   otrade.SetDeviationInPoints((ulong)MathMax(InpSlippage, MathRound(0.1 * risk / pt)));
   bool three = (s.tp2 > 0 && s.tp3 > 0);
   int  ok = 0;
   uint rc = 0;
   for(int j = 0; j < n; j++)
     {
      int    q = n == 1 ? 1 : j;                                 // one layer: TP2, like gold
      double tp = NormalizeDouble((!three || q == 0 ? s.tp1 : q == 1 ? s.tp2 : s.tp3) + delta, dg);
      string c = Tag(s.id8, j + 1);
      bool   r = s.dir > 0 ? otrade.Buy(lot, sy, 0, sl, tp, c) : otrade.Sell(lot, sy, 0, sl, tp, c);
      rc = otrade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED))
        {
         ok++;
         if(j == 0 && n > 1) GlobalVariableSet(GvLay(s.id8, "K"), (double)otrade.ResultOrder());   // the position that closes at TP1
        }
      else
        {
         Print("MEEGO AI EA: ", sy, " order failed for ", s.id8, " part ", j + 1, ": ", rc, " ", otrade.ResultRetcodeDescription());
         if(rc == TRADE_RETCODE_NO_MONEY || rc == TRADE_RETCODE_MARKET_CLOSED) break;
        }
     }
   if(ok == 0)
     {
      GlobalVariableSet("MEEGO_T_" + s.id8, (double)TimeLocal() + (rc == TRADE_RETCODE_NO_MONEY ? 300 : 60));
      OtherNote(i, s.id8, rc == TRADE_RETCODE_NO_MONEY ? "not enough margin, trying again" : "the broker refused the order, trying again");
      return(0);
     }
   GlobalVariableSet(GvLay(s.id8, "T1"), MathAbs(s.tp1 - s.entry));
   GlobalVariableSet(GvLay(s.id8, "T2"), three ? MathAbs(s.tp2 - s.entry) : 0);
   if(s.lifeH > 0) GlobalVariableSet(GvEnd(s.id8), (double)TimeTradeServer() + s.lifeH * 3600.0 - ((double)TimeGMT() - s.time / 1000.0));
   Print("MEEGO AI EA: opened ", (s.dir > 0 ? "BUY " : "SELL "), sy, " ", s.kind, " ", s.id8, ": ", ok, " x ", DoubleToString(lot, 2), " lot, the full SL is ", DoubleToString(ok * lot * loss1, 2), cur, " (", DoubleToString(ok * lot * loss1 / money * 100.0, 1), "% of the balance)");
   return(1);
  }
// TP1's own position was closed by its TP (price can touch it between two looks)
bool OtherTp1Done(string id8)
  {
   if(GlobalVariableCheck(GvLay(id8, "H"))) return(true);
   if(!GlobalVariableCheck(GvLay(id8, "K"))) return(false);
   ulong t = (ulong)GlobalVariableGet(GvLay(id8, "K"));
   if(PositionSelectByTicket(t) || !HistorySelectByPosition((long)t)) return(false);
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      GlobalVariableDel(GvLay(id8, "K"));                       // looked up once
      if(HistoryDealGetInteger(d, DEAL_REASON) != DEAL_REASON_TP) return(false);   // closed by hand: not a TP
      GlobalVariableSet(GvLay(id8, "H"), 1);
      return(true);
     }
   return(false);
  }
// Open forex / crypto trades, every second, also while gold is closed: the time limit, the bot's early close, and the SL after TP1 and TP2 (never back)
void ManageOther()
  {
   string ids[], syms[], seen = "";
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      string sy = PositionGetString(POSITION_SYMBOL), id = IdOf(PositionGetString(POSITION_COMMENT));
      if(!IsOther(sy) || StringLen(id) == 0 || StringFind(seen, id) >= 0) continue;
      seen += id + ",";
      int n = ArraySize(ids);
      ArrayResize(ids, n + 1);
      ArrayResize(syms, n + 1);
      ids[n] = id;
      syms[n] = sy;
     }
   if(ArraySize(ids) == 0 || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) return;
   for(int x = 0; x < ArraySize(ids); x++)
     {
      string  id = ids[x], sy = syms[x], hold = "MEEGO_W_" + id;
      MqlTick k;
      if(!OtherTick(sy, k)) continue;                           // closed now
      if(GlobalVariableCheck(hold) && (double)TimeLocal() < GlobalVariableGet(hold)) continue;   // the broker just refused a change
      int si = -1;
      for(int i = 0; i < ArraySize(g_oth); i++) if(g_oth[i].id8 == id) si = i;
      bool late = (GlobalVariableCheck(GvEnd(id)) && (double)TimeTradeServer() >= GlobalVariableGet(GvEnd(id)));
      bool ended = (si >= 0 && (g_oth[si].status == "closed" || g_oth[si].status == "cancelled"));
      int    dg = (int)SymbolInfoInteger(sy, SYMBOL_DIGITS), hit = si >= 0 ? g_oth[si].tpHit : 0;
      double pt = SymbolInfoDouble(sy, SYMBOL_POINT), gap = (double)(SymbolInfoInteger(sy, SYMBOL_TRADE_STOPS_LEVEL) + 5) * pt + (k.ask - k.bid);
      double t1 = GlobalVariableCheck(GvLay(id, "T1")) ? GlobalVariableGet(GvLay(id, "T1")) : 0, t2 = GlobalVariableCheck(GvLay(id, "T2")) ? GlobalVariableGet(GvLay(id, "T2")) : 0;
      if(hit < 1 && OtherTp1Done(id)) hit = 1;
      otrade.SetTypeFillingBySymbol(sy);
      ulong tk[];
      int   n = Tickets(id, tk);
      for(int i = 0; i < n; i++)
        {
         if(!PositionSelectByTicket(tk[i])) continue;
         if(late || ended)
           {
            if(otrade.PositionClose(tk[i])) Print("MEEGO AI EA: ", sy, " ", id, (late ? ": time limit, closed" : ": closed by the bot"));
            else GlobalVariableSet(hold, (double)TimeLocal() + 20);
            continue;
           }
         bool   buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         double open = PositionGetDouble(POSITION_PRICE_OPEN), cur = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
         double lock = OtherLock(hit, buy ? k.bid - open : open - k.ask, t1, t2);
         if(lock < 0) continue;
         double sl = NormalizeDouble(open + (buy ? lock : -lock), dg);
         if(cur != 0 && (buy ? cur >= sl - pt / 2 : cur <= sl + pt / 2)) continue;   // already there or better
         if(buy ? sl > k.bid - gap : sl < k.ask + gap) continue;                     // too close to the price for now
         if(otrade.PositionModify(tk[i], sl, tp)) Print("MEEGO AI EA: ", sy, " ", id, ": SL to ", DoubleToString(sl, dg), (lock > 0 ? " (TP1)" : " (entry)"));
         else GlobalVariableSet(hold, (double)TimeLocal() + 20);
        }
     }
  }
// New forex / crypto signals
void EnterOther()
  {
   int open = OtherOpen();
   for(int i = 0; i < ArraySize(g_oth); i++)
     {
      Sig s = g_oth[i];
      int b = OtherBase(s.sym);
      if(b < 0 || !OtherOn(b) || s.status != "running" || GlobalVariableCheck(GvDone(s.id8))) continue;
      if(HasAny(s.id8)) { GlobalVariableSet(GvDone(s.id8), 1); continue; }
      if(s.pending == 1) continue;
      if(s.tpHit > 0 || (long)TimeGMT() - (s.filled > 0 ? s.filled : s.time) / 1000 > O_AGE)
        {
         GlobalVariableSet(GvDone(s.id8), 2);
         OtherNote(b, s.id8, "too late to copy");
         continue;
        }
      if(open >= InpOtherMax) { OtherNote(b, s.id8, "the maximum number of forex / crypto signals is open"); continue; }
      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) continue;
      if(GlobalVariableCheck("MEEGO_T_" + s.id8) && (double)TimeLocal() < GlobalVariableGet("MEEGO_T_" + s.id8)) continue;
      int r = OpenOther(s, b);
      if(r > 0) { GlobalVariableSet(GvDone(s.id8), 1); open++; }
      if(r < 0) GlobalVariableSet(GvDone(s.id8), 3);
     }
  }
// Every second. Entries only with a fresh list of signals
void OtherWork()
  {
   ManageOther();
   if(TimeLocal() - g_fetched <= 120) EnterOther();
  }
// Header lines: what is switched on, and every forex / crypto signal
string OtherText()
  {
   string r = "\nForex: ", w = "";
   if(!InpForex && !InpCrypto) r = "\nForex: OFF | Crypto: OFF (switch on in the Inputs)";
   else
     {
      string a = "", b = "";
      for(int i = 0; i < 5; i++)
         if(OtherOn(i))
           {
            string n = OtherSym(i);
            if(StringLen(n) == 0) n = O_BASE[i] + " not found";
            if(i < 3) a += (StringLen(a) > 0 ? ", " : "") + n;
            else      b += (StringLen(b) > 0 ? ", " : "") + n;
           }
      r += (InpForex ? "ON (" + a + ")" : "OFF") + " | Crypto: " + (InpCrypto ? "ON (" + b + ")" : "OFF") + " | max " + DoubleToString(MathMax(0.1, MathMin(100, InpOtherMaxRisk)), 0) + "% risk a signal";
     }
   for(int i = 0; i < ArraySize(g_oth); i++)
     {
      Sig s = g_oth[i];
      int b = OtherBase(s.sym), p = CountOf(s.id8, true);
      if(b < 0 || (p == 0 && (s.status != "running" || !OtherOn(b)))) continue;
      int    d = OtherDigits(b);
      string sy = OtherSym(b), pips = "";
      MqlTick k;
      if(StringLen(sy) > 0 && SymbolInfoTick(sy, k) && k.bid > 0)
        {
         int v = (int)MathRound(((k.ask + k.bid) / 2 - s.entry) * s.dir / OtherPip(b));
         pips = " | " + (v >= 0 ? "+" : "") + IntegerToString(v) + " pips";
        }
      string t = (s.dir > 0 ? "BUY " : "SELL ") + s.sym + " " + s.kind + " @ " + DoubleToString(s.entry, d) + pips;
      if(p > 0) r += "\nIN TRADE: " + t + " | SL " + DoubleToString(s.slNow > 0 ? s.slNow : s.sl, d) + " | TP " + DoubleToString(s.tp1, d) + " / " + DoubleToString(s.tp2, d) + " / " + DoubleToString(s.tp3, d)
                     + (s.tpHit > 0 ? " | TP" + IntegerToString(s.tpHit) + " hit" : "") + " | " + IntegerToString(p) + " open";
      else
        {
         int n = NoteIndex(s.id8);
         w += "\nSIGNAL (not in trade): " + t + (n >= 0 ? " | " + g_note[n].why : "");
        }
     }
   return(r + w);
  }

// Entries and trade management, every second
void Work()
  {
   g_work = GetTickCount64();
   WatchTick();
   ManageBE();
   if(TimeLocal() - g_fetched > 120) return;      // no fresh signals: manage only
   AddLayers();
   int open = OpenSignalCount();
   for(int i = 0; i < ArraySize(g_sigs); i++)
     {
      Sig s = g_sigs[i];
      if(s.status != "running" || GlobalVariableCheck(GvDone(s.id8))) continue;
      if(HasAny(s.id8)) { GlobalVariableSet(GvDone(s.id8), 1); continue; }
      if(s.ready == 0) continue;                       // PR SOP: wait until the bot says the dashboard is ready
      bool pendingLimit = (s.order == "limit" && s.pending == 1);
      if(HasZone(s) && !pendingLimit)
        {
         int z = ZoneBroken(s) > 0 ? -1 : ZoneState(s);
         if(z < 0) { GlobalVariableSet(GvDone(s.id8), 2); continue; }
         if(z == 0)
           {
            // price has left the zone in the trade's direction: wait for it with limit orders at the edge of the zone
            double mk = s.dir > 0 ? SymbolInfoDouble(g_sym, SYMBOL_ASK) : SymbolInfoDouble(g_sym, SYMBOL_BID), edge = s.dir > 0 ? s.zHi : s.zLo;
            if(!InpLimitOrders || pendingLimit || (mk - edge) * s.dir <= 0 || open >= InpMaxSignals || !TradeOk(s)) continue;
            if(OpenSignal(s, edge)) { open++; Print("MEEGO AI EA: limit orders at the zone edge ", DoubleToString(edge, 2), " for ", s.id8); }
            else Hold(s);
            continue;
           }
        }
      else
        {
         long since = (s.filled > 0 ? s.filled : s.time) / 1000;
         if(!pendingLimit && (long)TimeGMT() - since > InpMaxAgeMin * 60) { GlobalVariableSet(GvDone(s.id8), 2); continue; } // too late to copy
        }
      if(pendingLimit && !InpLimitOrders)               // a limit signal: enter at market when the price is there
        {
         double q = s.dir > 0 ? SymbolInfoDouble(g_sym, SYMBOL_ASK) : SymbolInfoDouble(g_sym, SYMBOL_BID);
         if(q <= 0 || (q - s.entry) * s.dir > 0 || (double)TimeGMT() - s.time / 1000.0 > s.expireH * 3600.0) continue;
        }
      if(open >= InpMaxSignals || !TradeOk(s)) continue;
      if(OpenSignal(s)) open++;
      else Hold(s);
     }
  }

//+------------------------------------------------------------------+
// Prices for the bot (admin's key only, the bot refuses any other key). Never touches a trade.
string Letters(string s)
  {
   string r = "";
   for(int i = 0; i < StringLen(s); i++)
     {
      ushort c = StringGetCharacter(s, i);
      if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) r += ShortToString(c);
     }
   return(r);
  }
long UtcOffset() { return((long)MathRound(((double)TimeTradeServer() - (double)TimeGMT()) / 1800.0) * 1800); }   // server clock - UTC, seconds
string PriceQuery()
  {
   if(!g_admin || !InpSendData) return("");
   MqlTick k;
   if(!SymbolInfoTick(g_sym, k) || k.bid <= 0) return("");
   long age = (long)MathMax(0, (double)(TimeTradeServer() - k.time));
   return("&b=" + Letters(AccountInfoString(ACCOUNT_COMPANY)) + "&bid=" + DoubleToString(k.bid, _DigitsOf()) + "&ask=" + DoubleToString(k.ask, _DigitsOf()) + "&age=" + IntegerToString(age));
  }
int _DigitsOf() { return((int)SymbolInfoInteger(g_sym, SYMBOL_DIGITS)); }
bool AddCandles(string &body, string name, ENUM_TIMEFRAMES tf, int count)
  {
   MqlRates r[];
   ArraySetAsSeries(r, false);
   int n = CopyRates(g_sym, tf, 0, count, r), dg = _DigitsOf();
   if(n < 50) return(false);   // history still loading: next time
   long off = UtcOffset();
   body += name + "|";
   for(int i = 0; i < n; i++)
      body += IntegerToString((long)r[i].time - off) + "," + DoubleToString(r[i].open, dg) + "," + DoubleToString(r[i].high, dg) + "," + DoubleToString(r[i].low, dg) + "," + DoubleToString(r[i].close, dg) + ";";
   body += "\n";
   return(true);
  }
void SendData()
  {
   static datetime t1 = 0, t15 = 0, t60 = 0;
   if(!g_admin || !InpSendData || !TerminalInfoInteger(TERMINAL_CONNECTED)) return;
   datetime now = TimeLocal();
   if(now - t1 < 110) return;                                   // M1 every 2 minutes, M15 every 5, H1 every 15
   if((long)TimeTradeServer() - SymbolInfoInteger(g_sym, SYMBOL_TIME) > 600) { g_data = "market closed"; return; }
   string body = "MEEGO1|" + AccountInfoString(ACCOUNT_COMPANY) + "|" + AccountInfoString(ACCOUNT_SERVER) + "|" + g_sym + "\n";
   bool m1 = AddCandles(body, "1min", PERIOD_M1, 2000), m15 = false, h1 = false;
   if(now - t15 >= 290) m15 = AddCandles(body, "15min", PERIOD_M15, 500);
   if(now - t60 >= 890) h1 = AddCandles(body, "1h", PERIOD_H1, 2000);
   t1 = now;
   if(!m1 && !m15 && !h1) { g_data = "loading history"; return; }
   char   data[], res[];
   string hdrs;
   int    len = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   if(len > 1) ArrayResize(data, len - 1);                      // without the closing zero
   ResetLastError();
   int code = WebRequest("POST", InpUrl + "?feed=" + InpKey, "Content-Type: text/plain\r\n", 5000, data, res, hdrs);
   string ans = code > 0 ? CharArrayToString(res, 0, WHOLE_ARRAY, CP_UTF8) : "error " + IntegerToString(GetLastError());
   if(code == 200 && StringFind(ans, "OK|") == 0)
     {
      if(m15) t15 = now;
      if(h1) t60 = now;
      g_data = "sent " + TimeToString(now, TIME_MINUTES | TIME_SECONDS);
     }
   else
     {
      g_data = ans;
      Print("MEEGO AI EA: prices not accepted: " + ans);
     }
  }
//+------------------------------------------------------------------+
// 1.40: every second. The full check every InpPollSec seconds; in between only the price, when the bot asks for it
void OnTimer()
  {
   ulong now = GetTickCount64();
   WatchTick();
   OtherWork();
   if(g_polled == 0 || now - g_polled >= (ulong)MathMax(10, InpPollSec) * 1000) { g_polled = now; Poll(); return; }
   if(g_fast > 0 && now - g_px >= (ulong)g_fast * 1000) SendPrice();
   if(now - g_ptAt >= 2000) DrawPattern();
   if(g_ok) Header();
  }
// Only this broker's price, for the running pips in Telegram. Never touches a trade.
void SendPrice()
  {
   string q = PriceQuery();
   double bid = SymbolInfoDouble(g_sym, SYMBOL_BID);
   if(q == "" || !TerminalInfoInteger(TERMINAL_CONNECTED) || MathAbs(bid - g_pxBid) < 0.05) return;   // the price hasn't moved: nothing to send
   char   data[], res[];
   string hdrs;
   g_px = GetTickCount64();
   int    code = WebRequest("GET", InpUrl + "?px=" + InpKey + q, "", 3000, data, res, hdrs);
   string ans = code == 200 ? CharArrayToString(res, 0, WHOLE_ARRAY, CP_UTF8) : "";
   if(StringFind(ans, "F|") != 0) { g_fast = 0; return; }   // no luck: the next normal check starts it again
   g_fast = FastSec(ans);
   g_pxBid = bid;
  }
int FastSec(string line)
  {
   int n = (int)StringToInteger(StringSubstr(line, 2));
   return(n <= 0 ? 0 : MathMax(3, MathMin(60, n)));
  }
// Pips of a signal now, counted like the bot: from its entry to the middle of bid and ask
string PipsText(Sig &s)
  {
   double b = SymbolInfoDouble(g_sym, SYMBOL_BID), a = SymbolInfoDouble(g_sym, SYMBOL_ASK);
   if(b <= 0 || a <= 0 || s.pending == 1 || s.status != "running") return("");
   int p = (int)MathRound(((a + b) / 2 - s.entry) * s.dir / PIP);
   return(" | " + (p >= 0 ? "+" : "") + IntegerToString(p) + " pips");
  }
void Poll()
  {
   if(InpKey == "") { Comment("MEEGO AI EA: paste your EA key in the Inputs (send /ea in the bot)."); return; }
   string url = InpUrl + "?ea=" + InpKey + PriceQuery() + "&f=1" + (InpForex || InpCrypto || OtherOpen() > 0 ? "&x=1" : "");
   char   data[], res[];
   string hdrs;
   ResetLastError();
   g_ok = false;
   g_fast = 0;
   int code = WebRequest("GET", url, "", 10000, data, res, hdrs);
   if(code == -1)
     {
      int e = GetLastError();
      g_status = (e == 4014) ? "Allow WebRequest: Tools > Options > Expert Advisors > add https://euoqlrwlzxzszgzqhakv.supabase.co"
                             : "connection error " + IntegerToString(e);
      Comment("MEEGO AI EA: " + g_status);
      Work();
      return;
     }
   string body = CharArrayToString(res, 0, WHOLE_ARRAY, CP_UTF8);
   string lines[];
   int n = StringSplit(body, '\n', lines);
   if(n < 1 || StringFind(lines[0], "OK|") != 0)
     {
      Comment("MEEGO AI EA: " + (n > 0 ? lines[0] : "no answer") + " (HTTP " + IntegerToString(code) + ")");
      Work();
      return;
     }
   g_admin = (StringFind(lines[0], "|ADMIN") > 0);
   ArrayResize(g_sigs, 0);
   ArrayResize(g_oth, 0);
   ArrayResize(g_mz, 0);
   ArrayResize(g_ml, 0);
   ArrayResize(g_pat, 0);
   for(int i = 1; i < n; i++)
     {
      string line = lines[i];
      StringTrimRight(line);
      if(StringFind(line, "F|") == 0) { g_fast = FastSec(line); g_px = GetTickCount64(); continue; }
      if(StringFind(line, "P|") == 0)
        {
         Pat pt;
         if(!ParsePat(line, pt)) continue;
         int k = ArraySize(g_pat);
         ArrayResize(g_pat, k + 1);
         g_pat[k] = pt;
         continue;
        }
      if(StringFind(line, "Z|") == 0 || StringFind(line, "L|") == 0)
        {
         string f[];
         int    nf = StringSplit(line, '|', f);
         if(f[0] == "Z" && nf >= 6)
           {
            int k = ArraySize(g_mz); ArrayResize(g_mz, k + 1);
            g_mz[k].tf = (int)StringToInteger(f[1]); g_mz[k].dir = (int)StringToInteger(f[2]);
            g_mz[k].lo = StringToDouble(f[3]); g_mz[k].hi = StringToDouble(f[4]); g_mz[k].t = StringToInteger(f[5]);
           }
         if(f[0] == "L" && nf >= 5)
           {
            int k = ArraySize(g_ml); ArrayResize(g_ml, k + 1);
            g_ml[k].tf = (int)StringToInteger(f[1]); g_ml[k].v = StringToDouble(f[2]); g_ml[k].n = (int)StringToInteger(f[3]); g_ml[k].t = StringToInteger(f[4]);
           }
         continue;
        }
      Sig s;
      if(!ParseSig(line, s)) continue;
      if(OtherBase(s.sym) >= 0)
        {
         int o = ArraySize(g_oth);
         ArrayResize(g_oth, o + 1);
         g_oth[o] = s;
         continue;
        }
      if(!Wanted(s)) continue;
      int k = ArraySize(g_sigs);
      ArrayResize(g_sigs, k + 1);
      g_sigs[k] = s;
      Manage(s);
     }
   g_fetched = TimeLocal();
   Work();
   DrawZones();
   DrawPlans();
   DrawMap();
   DrawPattern();
   SendData();
   int waiting = 0;
   int sopWait = 0;
   for(int i = 0; i < ArraySize(g_sigs); i++)
      if(g_sigs[i].status == "running" && !GlobalVariableCheck(GvDone(g_sigs[i].id8))) { waiting++; if(g_sigs[i].ready == 0) sopWait++; }
   g_status = "connected - " + IntegerToString(ArraySize(g_sigs)) + " signals in feed - " + IntegerToString(waiting) + " waiting for entry" + (sopWait > 0 ? " (" + IntegerToString(sopWait) + " PR SOP: dashboard not ready)" : "") + " - " + IntegerToString(OpenSignalCount()) + " open - checked " + TimeToString(TimeLocal(), TIME_MINUTES | TIME_SECONDS);
   g_ok = true;
   Header();
  }
void Header()
  {
   string lotTxt = InpFixedLot > 0 ? IntegerToString(InpLayers) + " x " + DoubleToString(InpFixedLot, 2) + " lot" : "risk " + DoubleToString(InpRiskPct, 2) + "%";
   string gold = TradingText(), other = OtherText();
   if(gold == "\nIN TRADE: none" && StringFind(other, "IN TRADE:") >= 0) gold = "";
   Comment("MEEGO AI EA 1.46 (" + g_sym + ", " + lotTxt + (TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED) ? "" : ", ALGO TRADING IS OFF") + "): " + g_status + (Quiet() && GetTickCount64() - g_startAt > 120000 ? " - gold is closed, orders wait" : "") + gold + other + g_ptHead + (g_admin && InpSendData ? "\nPrices to the bot: " + g_data + (g_fast > 0 ? " - live every " + IntegerToString(g_fast) + " s" : "") : ""));
  }
//+------------------------------------------------------------------+

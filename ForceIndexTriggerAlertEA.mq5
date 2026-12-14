#property strict
#property version   "1.10"
#property description "Alerts when Force Index crosses upward through a trigger, opens a buy trade, and draws a vertical line."

#include <Trade/Trade.mqh>

input ENUM_TIMEFRAMES      InpTimeframe          = PERIOD_CURRENT;
input int                  InpForcePeriod        = 13;
input ENUM_MA_METHOD       InpMaMethod           = MODE_SMA;
input ENUM_APPLIED_VOLUME  InpAppliedVolume      = VOLUME_TICK;
input double               InpTriggerValue       = 0.0;
input bool                 InpSendPushAlert      = false;
input bool                 InpEnableAutoBuy      = true;
input double               InpLotSize            = 0.10;
input ulong                InpMagicNumber        = 610061;
input bool                 InpOnePositionPerSymbol = true;
input int                  InpSlippagePoints     = 20;
input int                  InpTrailingStopPoints = 300;
input int                  InpTrailingStepPoints = 50;

input string               InpVerticalLinePrefix = "FI_Alert_";
input color                InpLineColor          = clrLime;
input ENUM_LINE_STYLE      InpLineStyle          = STYLE_SOLID;
input int                  InpLineWidth          = 1;

input color                InpMonitorColor       = clrWhite;
input int                  InpMonitorFontSize    = 10;
input ENUM_BASE_CORNER     InpMonitorCorner      = CORNER_LEFT_UPPER;
input int                  InpMonitorX           = 10;
input int                  InpMonitorY           = 20;

int              g_forceHandle      = INVALID_HANDLE;
bool             g_wasAboveTrigger  = false;
bool             g_stateInitialized = false;
ENUM_TIMEFRAMES  g_monitorTimeframe = PERIOD_CURRENT;
string           g_tfLabel          = "";
string           g_monitorName      = "FI_Monitor_Display";
CTrade           g_trade;

string TimeframeToString(ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_M1:   return "M1";
      case PERIOD_M2:   return "M2";
      case PERIOD_M3:   return "M3";
      case PERIOD_M4:   return "M4";
      case PERIOD_M5:   return "M5";
      case PERIOD_M6:   return "M6";
      case PERIOD_M10:  return "M10";
      case PERIOD_M12:  return "M12";
      case PERIOD_M15:  return "M15";
      case PERIOD_M20:  return "M20";
      case PERIOD_M30:  return "M30";
      case PERIOD_H1:   return "H1";
      case PERIOD_H2:   return "H2";
      case PERIOD_H3:   return "H3";
      case PERIOD_H4:   return "H4";
      case PERIOD_H6:   return "H6";
      case PERIOD_H8:   return "H8";
      case PERIOD_H12:  return "H12";
      case PERIOD_D1:   return "D1";
      case PERIOD_W1:   return "W1";
      case PERIOD_MN1:  return "MN1";
      default:          return "UNKNOWN";
   }
}

bool CreateMonitorDisplay()
{
   if(ObjectFind(0, g_monitorName) >= 0)
      ObjectDelete(0, g_monitorName);

   if(!ObjectCreate(0, g_monitorName, OBJ_LABEL, 0, 0, 0))
   {
      Print("Failed to create monitor display label. Error: ", GetLastError());
      return false;
   }

   ObjectSetInteger(0, g_monitorName, OBJPROP_CORNER, InpMonitorCorner);
   ObjectSetInteger(0, g_monitorName, OBJPROP_XDISTANCE, InpMonitorX);
   ObjectSetInteger(0, g_monitorName, OBJPROP_YDISTANCE, InpMonitorY);
   ObjectSetInteger(0, g_monitorName, OBJPROP_COLOR, InpMonitorColor);
   ObjectSetInteger(0, g_monitorName, OBJPROP_FONTSIZE, InpMonitorFontSize);
   ObjectSetString(0, g_monitorName, OBJPROP_FONT, "Arial");
   ObjectSetString(0, g_monitorName, OBJPROP_TEXT, "Force Index Monitor: waiting for data...");
   return true;
}

bool GetCurrentForceValue(double &value)
{
   double buffer[];
   ArraySetAsSeries(buffer, true);

   int copied = CopyBuffer(g_forceHandle, 0, 0, 1, buffer);
   if(copied < 1)
      return false;

   value = buffer[0];
   return true;
}

double NormalizePrice(double price)
{
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   return NormalizeDouble(price, digits);
}

double GetMinStopDistancePrice()
{
   long stopLevelPoints = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   if(stopLevelPoints < 0)
      stopLevelPoints = 0;
   return (double)stopLevelPoints * _Point;
}

bool HasOpenBuyForSymbol()
{
   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      if((long)PositionGetInteger(POSITION_TYPE) != POSITION_TYPE_BUY)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;

      return true;
   }
   return false;
}

bool OpenBuyTrade()
{
   if(InpLotSize <= 0.0)
   {
      Print("Buy signal ignored: InpLotSize must be greater than 0.");
      return false;
   }

   double ask = 0.0;
   if(!SymbolInfoDouble(_Symbol, SYMBOL_ASK, ask) || ask <= 0.0)
   {
      Print("Buy signal ignored: unable to read valid Ask price.");
      return false;
   }

   double stopLoss = 0.0;
   if(InpTrailingStopPoints > 0)
   {
      double minStopDistance = GetMinStopDistancePrice();
      double rawStopLoss = ask - (InpTrailingStopPoints * _Point);
      if((ask - rawStopLoss) < minStopDistance)
         rawStopLoss = ask - minStopDistance;

      stopLoss = NormalizePrice(rawStopLoss);
      if(stopLoss <= 0.0 || stopLoss >= ask)
         stopLoss = 0.0;
   }

   g_trade.SetExpertMagicNumber((long)InpMagicNumber);
   g_trade.SetDeviationInPoints(InpSlippagePoints);

   if(!g_trade.Buy(InpLotSize, _Symbol, 0.0, stopLoss, 0.0, "FI upward trigger buy"))
   {
      PrintFormat(
         "Buy order failed. retcode=%I64u description=%s",
         g_trade.ResultRetcode(),
         g_trade.ResultRetcodeDescription()
      );
      return false;
   }

   PrintFormat(
      "Buy order opened. order=%I64u lots=%.2f sl=%.5f",
      g_trade.ResultOrder(),
      InpLotSize,
      stopLoss
   );
   return true;
}

void ExecuteBuyOnSignal()
{
   if(!InpEnableAutoBuy)
      return;

   if(InpOnePositionPerSymbol && HasOpenBuyForSymbol())
   {
      Print("Buy signal detected but skipped because an existing EA buy position is already open.");
      return;
   }

   OpenBuyTrade();
}

void ApplyTrailingStopToBuyPositions()
{
   if(InpTrailingStopPoints <= 0)
      return;

   double bid = 0.0;
   if(!SymbolInfoDouble(_Symbol, SYMBOL_BID, bid) || bid <= 0.0)
      return;

   double trailingDistance = InpTrailingStopPoints * _Point;
   double stepDistance = (InpTrailingStepPoints > 0) ? (InpTrailingStepPoints * _Point) : _Point;
   double minStopDistance = GetMinStopDistancePrice();

   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      if((long)PositionGetInteger(POSITION_TYPE) != POSITION_TYPE_BUY)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;

      double currentSl = PositionGetDouble(POSITION_SL);
      double currentTp = PositionGetDouble(POSITION_TP);

      double desiredSl = bid - trailingDistance;
      double highestAllowedSl = bid - minStopDistance;
      if(desiredSl > highestAllowedSl)
         desiredSl = highestAllowedSl;

      desiredSl = NormalizePrice(desiredSl);
      if(desiredSl <= 0.0 || desiredSl >= bid)
         continue;

      bool shouldModify = false;
      if(currentSl <= 0.0)
         shouldModify = true;
      else if((desiredSl - currentSl) >= stepDistance)
         shouldModify = true;

      if(!shouldModify)
         continue;

      if(!g_trade.PositionModify(ticket, desiredSl, currentTp))
      {
         PrintFormat(
            "Trailing stop update failed for position %I64u. retcode=%I64u description=%s",
            ticket,
            g_trade.ResultRetcode(),
            g_trade.ResultRetcodeDescription()
         );
      }
   }
}

void UpdateMonitorDisplay(double forceValue)
{
   string relation = "AT TRIGGER";
   if(forceValue > InpTriggerValue)
      relation = "ABOVE TRIGGER";
   else if(forceValue < InpTriggerValue)
      relation = "BELOW TRIGGER";

   string text = StringFormat(
      "Force Index Monitor\nTimeframe: %s\nForce Index: %.5f\nStatus: %s",
      g_tfLabel,
      forceValue,
      relation
   );

   ObjectSetString(0, g_monitorName, OBJPROP_TEXT, text);
}

void DrawVerticalAlertLine(datetime alertTime)
{
   string lineName = InpVerticalLinePrefix + IntegerToString((long)alertTime);
   if(ObjectFind(0, lineName) >= 0)
      return;

   if(!ObjectCreate(0, lineName, OBJ_VLINE, 0, alertTime, 0.0))
   {
      Print("Failed to create vertical line. Error: ", GetLastError());
      return;
   }

   ObjectSetInteger(0, lineName, OBJPROP_COLOR, InpLineColor);
   ObjectSetInteger(0, lineName, OBJPROP_STYLE, InpLineStyle);
   ObjectSetInteger(0, lineName, OBJPROP_WIDTH, InpLineWidth);
}

void TriggerUpCrossAlert(double forceValue)
{
   datetime now = TimeCurrent();
   DrawVerticalAlertLine(now);

   string message = StringFormat(
      "Force Index crossed UP trigger on %s (%s). FI=%.5f Trigger=%.5f",
      _Symbol,
      g_tfLabel,
      forceValue,
      InpTriggerValue
   );

   Alert(message);
   Print(message);

   if(InpSendPushAlert)
      SendNotification(message);

   ExecuteBuyOnSignal();
}

int OnInit()
{
   g_monitorTimeframe = (InpTimeframe == PERIOD_CURRENT) ? (ENUM_TIMEFRAMES)_Period : InpTimeframe;
   g_tfLabel          = TimeframeToString(g_monitorTimeframe);

   g_forceHandle = iForce(_Symbol, g_monitorTimeframe, InpForcePeriod, InpMaMethod, InpAppliedVolume);
   if(g_forceHandle == INVALID_HANDLE)
   {
      Print("Failed to create Force Index handle. Error: ", GetLastError());
      return INIT_FAILED;
   }

   CreateMonitorDisplay();

   double startForce = 0.0;
   if(GetCurrentForceValue(startForce))
   {
      g_wasAboveTrigger  = (startForce > InpTriggerValue);
      g_stateInitialized = true;
      UpdateMonitorDisplay(startForce);
   }
   else
   {
      ObjectSetString(0, g_monitorName, OBJPROP_TEXT,
                      StringFormat("Force Index Monitor\nTimeframe: %s\nForce Index: N/A\nStatus: waiting for data", g_tfLabel));
   }

   return INIT_SUCCEEDED;
}

void OnTick()
{
   if(g_forceHandle == INVALID_HANDLE)
      return;

   double currentForce = 0.0;
   if(!GetCurrentForceValue(currentForce))
      return;

   UpdateMonitorDisplay(currentForce);

   bool isAbove = (currentForce > InpTriggerValue);
   if(!g_stateInitialized)
   {
      g_wasAboveTrigger  = isAbove;
      g_stateInitialized = true;
      return;
   }

   if(!g_wasAboveTrigger && isAbove)
      TriggerUpCrossAlert(currentForce);

   g_wasAboveTrigger = isAbove;

   ApplyTrailingStopToBuyPositions();
}

void OnDeinit(const int reason)
{
   if(g_forceHandle != INVALID_HANDLE)
      IndicatorRelease(g_forceHandle);

   ObjectDelete(0, g_monitorName);
}

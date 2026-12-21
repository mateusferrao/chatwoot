# Money of the AI costs report and the monthly spend of an account: the real cost in USD, with the six
# decimals of the ledger (a call costs fractions of a cent), and what was charged in BRL.
module AutomatoAgents::UsageReportHelper
  def usage_usd(value)
    number_to_currency(value, unit: 'US$', format: '%u %n', negative_format: '-%u %n', precision: 6)
  end

  def usage_brl(value)
    number_to_currency(value, unit: 'R$', format: '%u %n', negative_format: '-%u %n', precision: 2)
  end
end

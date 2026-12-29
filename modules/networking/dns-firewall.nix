# Shared nftables rules rejecting off-net encrypted DNS (DoT/DoQ/DoH/DoH3)
# so LAN and container clients cannot bypass the local resolver stack.
{
  prefix,
  publicDnsExpr,
  commentPrefix ? "",
}:
''
  ${prefix} meta l4proto tcp th dport 853 reject with tcp reset comment "${commentPrefix}off-net DoT"
  ${prefix} meta l4proto udp th dport 853 reject with icmpx type port-unreachable comment "${commentPrefix}off-net DoQ"
  ${prefix} ip daddr ${publicDnsExpr} meta l4proto tcp th dport 443 reject with tcp reset comment "${commentPrefix}off-net DoH"
  ${prefix} ip daddr ${publicDnsExpr} meta l4proto udp th dport 443 reject with icmpx type port-unreachable comment "${commentPrefix}off-net DoH3"
''

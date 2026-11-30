module

-- A module-system file imported by a legacy one, which then also loads its private data.
public def triple (n : Nat) : Nat := n + n + n

def hidden : Nat := 7

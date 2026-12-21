---- MODULE Incarnation ----
EXTENDS Naturals, Sequences, Observed
VARIABLES row, input, cursor
\* Each event is <<command, epoch>>. States 1,2,4 are creating, active, removed.
Start == <<0,4,0>>
Step(r, e) ==
    CASE e[1] = "add" -> <<r[1]+1,1,0>>
      [] e[1] = "remove" -> <<r[1],4,0>>
      [] OTHER -> IF r[1] # e[2] \/ r[2] = 4 THEN r
                  ELSE IF e[1] = "gone" THEN <<r[1],4,0>> ELSE <<r[1],2,1>>
Answer(epoch, gone) == <<IF gone = 1 THEN "gone" ELSE "ok",epoch>>
Inputs(t) ==
    LET old == Answer(1,t[1])
        new == Answer(2,t[2])
    IN << <<"add",0>>, <<"remove",0>>, <<"add",0>>,
          IF t[3] = 1 THEN old ELSE new, IF t[3] = 1 THEN new ELSE old >>
Init == /\ input \in Traces /\ cursor = 0 /\ row = Start
Next == /\ cursor < 5
        /\ cursor' = cursor + 1
        /\ row' = Step(row, Inputs(input)[cursor'])
        /\ UNCHANGED input
Complete == {<<t[1], t[2], t[3]>> : t \in Traces} = (0..1) \X (0..1) \X (0..1)
Agreement == IF cursor = 0 THEN Len(input[4]) = 5 ELSE row = input[4][cursor]
Fenced == cursor # 5 \/ row = (IF input[2] = 0 THEN <<2,2,1>> ELSE <<2,4,0>>)
====

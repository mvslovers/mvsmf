//NOVOLDEL JOB (ACCT),'MVSMF NOVOL',CLASS=A,MSGCLASS=H
//* Removes the catalog entries of novol.jcl. NOSCRATCH: there is no data
//* set behind them.
//DELETE   EXEC PGM=IDCAMS
//SYSPRINT DD SYSOUT=*
//SYSIN    DD *
  DELETE @SEQ@ NOSCRATCH
  DELETE @PDS@ NOSCRATCH
  DELETE @TWO@ NOSCRATCH
  SET MAXCC = 0
/*

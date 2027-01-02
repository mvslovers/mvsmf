//NOVOLDS  JOB (ACCT),'MVSMF NOVOL',CLASS=A,MSGCLASS=H
//* Catalog entries on volume NOVOL1, which no system mounts (#707): one
//* name for a sequential data set, one for a library, one whose second
//* volume only is missing. Nothing is allocated. The suites replace
//* @SEQ@, @PDS@, @TWO@, @VOL@ and @DEV@ before submitting, and remove the
//* entries with novoldel.jcl.
//DEFINE   EXEC PGM=IDCAMS
//SYSPRINT DD SYSOUT=*
//SYSIN    DD *
  DELETE @SEQ@ NOSCRATCH
  DELETE @PDS@ NOSCRATCH
  DELETE @TWO@ NOSCRATCH
  SET MAXCC = 0
  DEFINE NONVSAM(NAME(@SEQ@) -
         VOLUMES(NOVOL1) DEVICETYPES(3350))
  DEFINE NONVSAM(NAME(@PDS@) -
         VOLUMES(NOVOL1) DEVICETYPES(3350))
  DEFINE NONVSAM(NAME(@TWO@) -
         VOLUMES(@VOL@ NOVOL1) DEVICETYPES(@DEV@ 3350))
/*

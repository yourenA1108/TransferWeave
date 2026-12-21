/* Local SAS 9.4 batch interchange. Work only on synthetic data in a fresh directory. */
options errorabend validvarname=v7;
%let twroot=%sysget(TW_RUN);
libname recent "&twroot/modern";
libname classic "&twroot/classic";
libname opposite "&twroot/source";
libname sendv5 xport "&twroot/from_sas_v5.xpt";
libname takev5 xport "&twroot/to_sas_v5.xpt" access=readonly;

proc format;
  value TWLONGFMT 1001='First' 1002='Second' 1003='Third';
run;

/* Generate expected values independently of either delivered file. */
data opposite.twtest;
  length shipment_id shipment_status 8 depot $32;
  label shipment_id='Unique reference from the regional warehouse dispatch register';
  format shipment_id TWLONGFMT.;
  shipment_id=1001; shipment_status=.A; depot='East'; output;
  shipment_id=1002; shipment_status=1;  depot='Central'; output;
  shipment_id=1003; shipment_status=._; depot='West'; output;
run;
data work.expected;
  set opposite.twtest;
  format shipment_id;
  label shipment_id=' ';
  rename shipment_id=SHIPMENT shipment_status=SHIPMEN1;
run;

/* V5 engine and extended macro are deliberately exercised separately. */
proc copy in=takev5 out=classic memtype=data;
  select TWTEST;
run;
libname takev5 clear;
filename twin "&twroot/to_sas_v8.xpt";
%xpt2loc(libref=recent,filespec=twin)
filename twin clear;

%macro twcheck(actual,expected,id,status);
  /* Force a row/metadata check even if the dataset is empty. */
  data _null_;
    if 0 then set &actual nobs=n;
    if n ne 3 or vlength(&id) ne 8 or vlength(&status) ne 8 or vlength(depot) ne 32 then abort cancel;
    %if &id=shipment_id %then %do;
      if vlabel(&id) ne 'Unique reference from the regional warehouse dispatch register' then abort cancel;
      if upcase(vformatn(&id)) ne 'TWLONGFMT' then abort cancel;
    %end;
    %else %do;
      if vlabel(&id) ne 'Unique reference from the regional wareh' then abort cancel;
    %end;
    stop;
  run;
  /* Compare values and missing codes with no tolerance or formatted conversion. */
  data _null_;
    set &actual end=last;
    set &expected(rename=(&id=expectid &status=expectst depot=expectdp));
    if &id ne expectid or &status ne expectst or depot ne expectdp then abort cancel;
    if last and _n_=3 then put "TW_VERIFIED &actual";
  run;
%mend;
%twcheck(classic.twtest,work.expected,SHIPMENT,SHIPMEN1)
%twcheck(recent.twtest,opposite.twtest,shipment_id,shipment_status)

/* Write fresh independent fixtures. Never copy the offered XPT files back. */
data work.twtest;
  set work.expected;
run;
proc copy in=work out=sendv5 memtype=data;
  select twtest;
run;
libname sendv5 clear;
filename twout "&twroot/from_sas_v8.xpt";
%loc2xpt(libref=opposite,memlist=twtest,filespec=twout,format=V9)
filename twout clear;
%put TW_FINISHED &sysvlong4;

function run_adaptive_p2_b()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); addpath(thisDir);
outDir=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_adaptive_p2'); if ~exist(outDir,'dir'), mkdir(outDir); end
ACC=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_stereoparams_rect_lut');
L=imread(fullfile(ACC,'rect_left_gray.png')); R=imread(fullfile(ACC,'rect_right_gray.png'));
ML=imread(fullfile(ACC,'rect_left_mask.png'))>0; MR=imread(fullfile(ACC,'rect_right_mask.png'))>0;
cfg=struct('H',480,'W',640,'D',64,'CBITS',24,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
dRef=disparitySGM(L,R,'DisparityRange',[0 64],'UniquenessThreshold',0); ok=~isnan(dRef); ref=double(dRef);
G=im2double(L); Gs=imgaussfilt(G,2.0); G2=imgaussfilt(G.^2,2.0); S=sqrt(max(G2-Gs.^2,0));
WT=ML & MR & ok & (S<0.015); TT=ML & MR & ok & (S>0.04);
C5L=census_gen(L,2); C5R=census_gen(R,2); C=double(cost_hybrid(C5L,C5R,L,R,cfg,'ad',0.8,24));
wb=double(S<0.015); wramp=min(max((0.025-S)/(0.025-0.010),0),1);
specs={
 'texbin_low48_hi96', 48,96,'bin';
 'texbin_low64_hi96', 64,96,'bin';
 'texbin_low64_hi128',64,128,'bin';
 'texramp_low48_hi96',48,96,'ramp';
 'texramp_low64_hi96',64,96,'ramp';
};
for i=1:size(specs,1)
 nm=specs{i,1}; lo=specs{i,2}; hi=specs{i,3}; kind=specs{i,4}; if strcmp(kind,'bin'), w=wb; else, w=wramp; end
 p2map=lo+(hi-lo)*w; cfg2=cfg; cfg2.use_map=true; cfg2.use_edge=false; cfg2.P2map=p2map;
 [dm,Sm]=sgm_4path_ref_p2(C,cfg2); r=sgm_backend_ref(Sm,cfg); eval_save(nm,r,dm,ref,WT,TT,outDir,cfg2,true);
end
% edge adaptive with higher base low
for lo=[32 48 64]
 for hi=[96]
  for thr=[12 20]
   cfg2=cfg; cfg2.use_map=false; cfg2.use_edge=true; cfg2.I=double(L); cfg2.p2low=lo; cfg2.p2high=hi; cfg2.edge_thr=thr;
   [dm,Sm]=sgm_4path_ref_p2(C,cfg2); r=sgm_backend_ref(Sm,cfg); eval_save(sprintf('edge_low%d_hi%d_thr%d',lo,hi,thr),r,dm,ref,WT,TT,outDir,cfg2,true);
  end
 end
end
% combined low=48/64 map base, edge threshold
for lo=[48 64]
 for hi=[96]
  for thr=[12]
   p2map=lo+(hi-lo)*wb; cfg2=cfg; cfg2.use_map=true; cfg2.use_edge=true; cfg2.I=double(L); cfg2.p2low=lo; cfg2.P2map=p2map; cfg2.p2high=hi; cfg2.edge_thr=thr;
   [dm,Sm]=sgm_4path_ref_p2(C,cfg2); r=sgm_backend_ref(Sm,cfg); eval_save(sprintf('combo_low%d_hi%d_thr%d',lo,hi,thr),r,dm,ref,WT,TT,outDir,cfg2,true);
  end
 end
end
end

function eval_save(nm,r,dm,ref,WT,TT,outDir,cfg,saveit)
dfin=double(r.disp_final)/16; dm=double(dm); err=abs(dfin-ref); mraw=WT&r.valid_raw;
WTraw=100*mean(r.valid_raw(WT)); WTlow=100*mean(r.confidence(WT)<8); rawmae=mean(err(mraw)); rawp1=100*mean(err(mraw)<=1); rawp2=100*mean(err(mraw)<=2);
mae=mean(err(WT)); med=median(err(WT)); p1=100*mean(err(WT)<=1); p2=100*mean(err(WT)<=2); ttmae=mean(err(TT)); ttp1=100*mean(err(TT)<=1); gx=mean(mean(abs(diff(dm,1,2))));
fprintf('P2RESULT %-24s WTraw=%5.1f%% rawMAE=%5.2f raw<=1=%5.1f%% raw<=2=%5.1f%% filledMAE=%5.2f Med=%5.2f filled<=1=%5.1f%% filled<=2=%5.1f%% TT_MAE=%5.2f TT<=1=%5.1f%% ALLgrad=%5.2f\n',nm,WTraw,rawmae,rawp1,rawp2,mae,med,p1,p2,ttmae,ttp1,gx);
if saveit
 vis=uint8(255*min(max(dfin/63,0),1)); imwrite(ind2rgb(vis+1,jet(256)),fullfile(outDir,[nm '_filled.png']));
end
end
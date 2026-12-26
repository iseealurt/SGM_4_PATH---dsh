function run_head_exp()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); outDir=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_head_exp'); if ~exist(outDir,'dir'), mkdir(outDir); end
ACC=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_stereoparams_rect_lut'); L0=imread(fullfile(ACC,'rect_left_gray.png')); R0=imread(fullfile(ACC,'rect_right_gray.png'));
ML=imread(fullfile(ACC,'rect_left_mask.png'))>0; MR=imread(fullfile(ACC,'rect_right_mask.png'))>0;
cfg=struct('H',480,'W',640,'D',64,'CBITS',24,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
% built-in reference
dRef=disparitySGM(L0,R0,'DisparityRange',[0 64],'UniquenessThreshold',0); refv=~isnan(dRef);
% weak texture masks
G=im2double(L0); Gs=imgaussfilt(G,2.0); G2=imgaussfilt(G.^2,2.0); S=sqrt(max(G2-Gs.^2,0));
WT1=ML & MR & (S<0.015); WT2=ML & MR & (S<0.025);
% preprocessed images
Ls=single(imgaussfilt(L0,0.8)); Rs=single(imgaussfilt(R0,0.8));
L1=uint8(imgaussfilt(L0,1.2)); R1=uint8(imgaussfilt(R0,1.2));
Lm=medfilt2(L0,[3 3]); Rm=medfilt2(R0,[3 3]);
Lc=adapthisteq(L0); Rc=adapthisteq(R0);
% gradient maps
gx=[-1 0 1; -2 0 2; -1 0 1];
gL=double(imfilter(double(L0),gx,'replicate')); gR=double(imfilter(double(R0),gx,'replicate'));
% census caches
C5L=census_gen(L0,2); C5R=census_gen(R0,2); C7L=census_gen(L0,3); C7R=census_gen(R0,3);
C5Ls=census_gen(uint8(imgaussfilt(L0,0.8)),2); C5Rs=census_gen(uint8(imgaussfilt(R0,0.8)),2);
C5L1=census_gen(L1,2); C5R1=census_gen(R1,2);
C5Lm=census_gen(Lm,2); C5Rm=census_gen(Rm,2);
C5Lc=census_gen(Lc,2); C5Rc=census_gen(Rc,2);
names={}; Cmat={};
% variants
names{end+1}='baseline_5x5'; Cmat{end+1}=cost_hamming(C5L,C5R,cfg,24);
names{end+1}='gauss0.8_5x5'; Cmat{end+1}=cost_hamming(C5Ls,C5Rs,cfg,24);
names{end+1}='gauss1.2_5x5'; Cmat{end+1}=cost_hamming(C5L1,C5R1,cfg,24);
names{end+1}='median3_5x5'; Cmat{end+1}=cost_hamming(C5Lm,C5Rm,cfg,24);
names{end+1}='clahe_5x5'; Cmat{end+1}=cost_hamming(C5Lc,C5Rc,cfg,24);
names{end+1}='census7x7'; Cmat{end+1}=cost_hamming(C7L,C7R,cfg,48);
C5=double(cost_hamming(C5L,C5R,cfg,24)); C7=double(cost_hamming(C7L,C7R,cfg,48));
names{end+1}='census5+7_avg'; Cmat{end+1}=uint16(round(0.5*C5+0.5*C7));
names{end+1}='census5+7_70_30'; Cmat{end+1}=uint16(round(0.7*C5+0.3*C7));
names{end+1}='census5_ad30'; Cmat{end+1}=cost_hybrid(C5L,C5R,L0,R0,cfg,'ad',0.7,24);
names{end+1}='census5_ad50'; Cmat{end+1}=cost_hybrid(C5L,C5R,L0,R0,cfg,'ad',0.5,24);
names{end+1}='census5_grad30'; Cmat{end+1}=cost_hybrid(C5L,C5R,gL,gR,cfg,'grad',0.7,32);
% aggregation controls (head baseline, vary P2)
extra={};
for P2=[48 96]
 cfg2=cfg; cfg2.P2=P2; [dm,Sm]=sgm_4path_ref(C5,cfg2); r2=sgm_backend_ref(Sm,cfg2);
 eval_and_save(names{1},r2,dm,dRef,WT1,WT2,outDir,sprintf('p2_%d',P2)); %#ok<NASGU>
end
% evaluate head variants
for i=1:numel(names)
 [dm,Sm]=sgm_4path_ref(Cmat{i},cfg); r=sgm_backend_ref(Sm,cfg); eval_and_save(names{i},r,dm,dRef,WT1,WT2,outDir,sprintf('v%02d',i));
end
end

function eval_and_save(nm,r,dm,dRef,WT1,WT2,outDir,tag)
dfin=double(r.disp_final)/16; dmm=double(dm); ref=double(dRef); ok=~isnan(ref);
m1=WT1&ok; m2=WT2&ok; err=abs(dfin-ref);
rawv=mean(r.valid_raw(m1)); low=mean(r.confidence(m1)<8); mae=mean(err(m1)); medae=median(err(m1)); p1=mean(err(m1)<=1); p2=mean(err(m1)<=2);
mae2=mean(err(m2)); p1_2=mean(err(m2)<=1); mraw=WT1&ok&r.valid_raw; rawmae=mean(err(mraw)); rawmed=median(err(mraw)); rawp1=mean(err(mraw)<=1); rawp2=mean(err(mraw)<=2);
gxall=mean(mean(abs(diff(dmm,1,2))));
gxwt=mean(mean(abs(diff(dfin.*(WT1),1,2))));
fprintf('RESULT %-20s WTraw=%5.1f%% WTlow=%5.1f%% WT_MAE=%5.2f WT_Med=%5.2f WT<=1px=%5.1f%% WT<=2px=%5.1f%% | WTbroad_MAE=%5.2f <=1=%5.1f%% | ALLgrad=%5.2f | RAWvalidacc: MAE=%5.2f Med=%5.2f <=1=%5.1f%% <=2=%5.1f%%\n',nm,100*rawv,100*low,mae,medae,100*p1,100*p2,mae2,100*p1_2,gxall,rawmae,rawmed,100*rawp1,100*rawp2);
vis=uint8(255*min(max(dmm/63,0),1)); imwrite(ind2rgb(vis+1,jet(256)),fullfile(outDir,[tag '_' nm '_wta.png']));
visf=uint8(255*min(max(dfin/63,0),1)); imwrite(ind2rgb(visf+1,jet(256)),fullfile(outDir,[tag '_' nm '_filled.png']));
end
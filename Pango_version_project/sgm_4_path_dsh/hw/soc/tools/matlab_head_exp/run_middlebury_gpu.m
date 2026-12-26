function run_middlebury_gpu()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); addpath(thisDir);
outDir=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_middlebury_gpu'); if ~exist(outDir,'dir'), mkdir(outDir); end
root=fullfile(getenv('TEMP'),'middlebury2014');
scenes={'Adirondack','Motorcycle','Piano','Playroom'};
variants={
 'census5_P2_24','base',24,false;
 'ADcensus_P2_24','ad',24,false;
 'ADcensus_P2_64','ad',64,false;
 'ADcensus_adapt_low64_high96','ad',24,true;
 'ternary_t2_P2_24','tern',24,false;
 'ternary_t2_P2_64','tern',64,false;
};
cfg=struct('H',480,'W',640,'D',64,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
fid=fopen(fullfile(outDir,'metrics_middlebury_gpu.csv'),'w');
fprintf(fid,'scene,variant,WT_raw_valid_pct,WT_raw_MAE,WT_raw_bad1_pct,WT_MAE,WT_bad1_pct,WT_bad2_pct,WT_bad4_pct,ALL_raw_valid_pct,ALL_raw_MAE,ALL_raw_bad1_pct,ALL_MAE,ALL_bad1_pct,ALL_bad2_pct,ALL_bad4_pct,WT_std_pct,GT_valid_pct\n');
fclose(fid);
dummy=gpuArray(zeros(8,'uint32')); popcount24_gpu(dummy); wait(gpuDevice); % warmup
for si=1:numel(scenes)
    sc=scenes{si}; d=fullfile(root,sc);
    im0=imread(fullfile(d,'im0.png')); im1=imread(fullfile(d,'im1.png'));
    if ndims(im0)==3, g0=rgb2gray(im0); g1=rgb2gray(im1); else, g0=im0; g1=im1; end
    L=imresize(g0,[480 640],'bilinear'); R=imresize(g1,[480 640],'bilinear');
    gt=readPFM(fullfile(d,'disp0.pfm'),true); W0=size(gt,2); gt(~isfinite(gt))=0;
    gt=imresize(gt,[480 640],'bilinear')*(640/W0);
    mask=imresize(imread(fullfile(d,'disp0-n.pgm')),[480 640],'nearest')>0;
    valid=mask & isfinite(gt) & gt>=0 & gt<=63;
    G=im2double(L); Gs=imgaussfilt(G,2.0); G2=imgaussfilt(G.^2,2.0); S=sqrt(max(G2-Gs.^2,0));
    WT30=valid & (S<=quantile(S(valid),0.30)); WTabs=valid & (S<0.015);
    fprintf('SCENE %s image %dx%d GTvalid640=%.1f%% WT30=%.1f%% WTabs=%.1f%% GTmed=%.2f\n',sc,size(g0,2),size(g0,1),100*mean(valid(:)),100*mean(WT30(:)),100*mean(WTabs(:)),median(gt(valid)));
    P2map=64+32*double(S<0.015);
    % cost volumes
    C5L=census_gen(L,2); C5R=census_gen(R,2);
    [TgL,TlL]=ternary_codes(L,2); [TgR,TlR]=ternary_codes(R,2);
    t0=tic; [Cbase,tc]=hamming_cost_gpu(C5L,C5R,cfg,24); fprintf('  GPU base cost %.2fs\n',gather(tc));
    t0=tic; [Cad,tca]=ad_census_cost_gpu(C5L,C5R,L,R,cfg,0.8,24); fprintf('  GPU AD cost %.2fs\n',gather(tca));
    t1=tic; [Ctern,tct]=ternary_cost_gpu(TgL,TlL,TgR,TlR,cfg); fprintf('  GPU tern cost %.2fs\n',gather(tct));
    for vi=1:size(variants,1)
        nm=variants{vi,1}; kind=variants{vi,2}; P2v=variants{vi,3}; adapt=variants{vi,4};
        if strcmp(kind,'base'), C=Cbase; elseif strcmp(kind,'ad'), C=Cad; else, C=Ctern; end
        cfgv=cfg; cfgv.P2=P2v; if adapt, cfgv.P2map=P2map; end
        tic; [dmg,Smg,tsg]=sgm_4path_gpu(C,cfgv); tsg=gather(tsg); SsumCPU=gather(Smg);
        res=sgm_backend_ref(SsumCPU,cfg); tgpu=toc;
        dm=double(gather(dmg)); dfin=double(res.disp_final)/16;
        err=abs(dfin-gt); mraw=WT30 & res.valid_raw; eraw=abs(dm-gt);
        WTraw=100*mean(res.valid_raw(WT30)); WTrawMAE=mean(eraw(mraw)); WTrawbad1=100*mean(eraw(mraw)>1);
        WTmae=mean(err(WT30)); WTb1=100*mean(err(WT30)>1); WTb2=100*mean(err(WT30)>2); WTb4=100*mean(err(WT30)>4);
        ALLraw=100*mean(res.valid_raw(valid)); ALLrawMAE=mean(eraw(valid & res.valid_raw)); ALLrawb1=100*mean(eraw(valid & res.valid_raw)>1);
        ALLmae=mean(err(valid)); ALLb1=100*mean(err(valid)>1); ALLb2=100*mean(err(valid)>2); ALLb4=100*mean(err(valid)>4);
        fprintf('MBRESULT %-9s %-28s WTraw=%5.1f%% WTrawMAE=%5.2f WTrawbad1=%5.1f%% WT_MAE=%5.2f WTbad1=%5.1f%% WTbad2=%5.1f%% WTbad4=%5.1f%% ALLraw=%5.1f%% ALLrawMAE=%5.2f ALLrawbad1=%5.1f%% ALL_MAE=%5.2f ALLbad1=%5.1f%% ALLbad2=%5.1f%% ALLbad4=%5.1f%% WTabs=%5.1f%%\n',sc,nm,WTraw,WTrawMAE,WTrawbad1,WTmae,WTb1,WTb2,WTb4,ALLraw,ALLrawMAE,ALLrawb1,ALLmae,ALLb1,ALLb2,ALLb4,100*mean(WTabs));
        fid=fopen(fullfile(outDir,'metrics_middlebury_gpu.csv'),'a');
        fprintf(fid,'%s,%s,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f\n',sc,nm,WTraw,WTrawMAE,WTrawbad1,WTmae,WTb1,WTb2,WTb4,ALLraw,ALLrawMAE,ALLrawb1,ALLmae,ALLb1,ALLb2,ALLb4,100*mean(WT30(:)),100*mean(valid(:)));
        fclose(fid);
        vis=uint8(255*min(max(dfin/63,0),1)); imwrite(ind2rgb(vis+1,jet(256)),fullfile(outDir,sprintf('%s_%s_filled.png',sc,nm)));
        if vi==1
            visgt=uint8(255*min(max(gt/63,0),1)); imwrite(ind2rgb(visgt+1,jet(256)),fullfile(outDir,sprintf('%s_GT.png',sc)));
            visL=uint8(255*min(max(double(L)/255,0),1)); imwrite(visL,fullfile(outDir,sprintf('%s_left_gray.png',sc)));
        end
        fprintf('  %s %s SGM_gpu=%.2fs backend=%.2fs total=%.2fs\n',sc,nm,tsg,tgpu-tsg,tgpu);
    end
    clear Cbase Cad Ctern dmg Smg SsumCPU C5L C5R TgL TlL TgR TlR
end
fprintf('MIDDLEBURY_DONE\n');
end
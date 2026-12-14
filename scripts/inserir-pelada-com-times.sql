-- Insere uma pelada que já aconteceu, com os times já definidos, direto na tabela peladamas_documents.
-- Depois de rodar, a pelada aparece no app como se os times tivessem sido sorteados ali:
-- dá para anotar partidas, gols e assistências normalmente.
--
-- Como usar:
--   1. Preencha a data, o tempo de cada partida e os times (bloco "PREENCHA AQUI").
--      Escreva cada nome igual ao Ranking Geral do app (ou um apelido salvo lá).
--      Maiúsculas, acentos e espaços extras não importam.
--   2. Rode o script inteiro no SQL Editor do banco.
--   3. Se algum nome não for encontrado, nada é gravado e a mensagem de erro lista o que corrigir.
--      Jogador novo: cadastre-o antes na aba Ranking do app e rode de novo.
--
-- O script lê o ranking_geral.csv do banco para pegar o id e a nota de cada jogador,
-- escolhe o próximo número de pelada livre e grava dois documentos:
--   peladas/pelada_N.csv           (convocados, data, tempo de partida, ponteiro para os times)
--   partidas/pelada_N_<uuid>.json  (times, sem partidas)

DO $$
DECLARE
  -- ===================== PREENCHA AQUI =====================
  v_data     date := '2026-12-13';          -- dia em que a pelada aconteceu (AAAA-MM-DD)
  v_duracao  int  := 10;                    -- minutos de cada partida (1 a 90)
  v_primeiro_e_referencia boolean := true;  -- true: o 1º nome de cada time é a referência ("Time de Fulano")
                                            -- false: referência = maior nota, como no sorteio do app
  v_times    jsonb := '[
    ["Jogador Á", "Jogador 02", "Jogador 03", "Jogador 04", "Jogador 05"],
    ["Jogador 06", "Jogador 07", "Jogador 08", "Jogador 09", "Jogador 10"],
    ["Jogador 11", "Jogador 12", "Jogador 13", "Jogador 14", "Jogador 15"]
  ]';
  -- =========================================================

  crlf constant text := chr(13) || chr(10);
  v_ranking    text;
  v_erros      text;
  v_numero     int;
  v_arquivo    text;
  v_criada_em  text;
  v_csv        text;
  v_json       jsonb;
BEGIN
  IF to_regclass('public.peladamas_documents') IS NULL THEN
    RAISE EXCEPTION 'Tabela peladamas_documents não existe neste banco. Confira se está no banco certo.';
  END IF;
  IF v_duracao NOT BETWEEN 1 AND 90 THEN
    RAISE EXCEPTION 'O tempo de partida deve ficar entre 1 e 90 minutos.';
  END IF;
  IF jsonb_typeof(v_times) <> 'array' OR jsonb_array_length(v_times) < 2 THEN
    RAISE EXCEPTION 'Informe pelo menos 2 times.';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_times) t WHERE jsonb_typeof(t) <> 'array' OR jsonb_array_length(t) = 0) THEN
    RAISE EXCEPTION 'Cada time precisa ser uma lista com pelo menos 1 nome.';
  END IF;

  SELECT content INTO v_ranking FROM peladamas_documents WHERE path = 'ranking_geral.csv';
  IF v_ranking IS NULL THEN
    RAISE EXCEPTION 'ranking_geral.csv não encontrado. Salve o Ranking Geral pelo app primeiro.';
  END IF;
  IF position('"' IN v_ranking) > 0 THEN
    RAISE EXCEPTION 'O ranking tem nomes com aspas ou ponto e vírgula; este script não trata esse caso.';
  END IF;

  -- Ranking: id;nome;apelidos;estrelas (estrelas com vírgula decimal, ex.: 3,5)
  CREATE TEMP TABLE _ranking ON COMMIT DROP AS
  SELECT f[1] AS id, f[2] AS nome, coalesce(f[3], '') AS apelidos, f[4] AS estrelas_txt,
         replace(f[4], ',', '.')::numeric AS estrelas, ord
  FROM (
    SELECT string_to_array(linha, ';') AS f, ord
    FROM regexp_split_to_table(replace(v_ranking, chr(65279), ''), '\r?\n') WITH ORDINALITY AS l(linha, ord)
    WHERE ord > 1 AND btrim(linha) <> ''
  ) r;

  -- Mesma normalização do app: sem caracteres invisíveis, sem acento, minúsculas, espaços únicos.
  CREATE TEMP TABLE _nomes ON COMMIT DROP AS
  SELECT DISTINCT r.id,
    regexp_replace(btrim(lower(translate(
      regexp_replace(n.alias, '[­​-‏‪-‮⁠-⁤﻿]', '', 'g'),
      'áàâãäåéèêëíìîïóòôõöúùûüçñýÿÁÀÂÃÄÅÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑÝ',
      'aaaaaaeeeeiiiiooooouuuucnyyaaaaaaeeeeiiiiooooouuuucny'))), '\s+', ' ', 'g') AS chave
  FROM _ranking r
  CROSS JOIN LATERAL unnest(array[r.nome] || string_to_array(r.apelidos, '|')) AS n(alias)
  WHERE btrim(n.alias) <> '';

  CREATE TEMP TABLE _escalados ON COMMIT DROP AS
  SELECT t.ord AS time_n, p.ord AS pos, p.nome AS digitado,
    regexp_replace(btrim(lower(translate(
      regexp_replace(p.nome, '[­​-‏‪-‮⁠-⁤﻿]', '', 'g'),
      'áàâãäåéèêëíìîïóòôõöúùûüçñýÿÁÀÂÃÄÅÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑÝ',
      'aaaaaaeeeeiiiiooooouuuucnyyaaaaaaeeeeiiiiooooouuuucny'))), '\s+', ' ', 'g') AS chave,
    NULL::text AS id
  FROM jsonb_array_elements(v_times) WITH ORDINALITY AS t(lista, ord)
  CROSS JOIN LATERAL jsonb_array_elements_text(t.lista) WITH ORDINALITY AS p(nome, ord);

  UPDATE _escalados e SET id = (SELECT min(n.id) FROM _nomes n WHERE n.chave = e.chave)
  WHERE (SELECT count(DISTINCT n.id) FROM _nomes n WHERE n.chave = e.chave) = 1;

  SELECT string_agg(msg, crlf) INTO v_erros FROM (
    SELECT format('Time %s: "%s" não está no Ranking Geral.', time_n, digitado) AS msg
    FROM _escalados e WHERE id IS NULL AND NOT EXISTS (SELECT 1 FROM _nomes n WHERE n.chave = e.chave)
    UNION ALL
    SELECT format('Time %s: "%s" serve para mais de um jogador do ranking; use o nome completo.', time_n, digitado)
    FROM _escalados e WHERE id IS NULL AND EXISTS (SELECT 1 FROM _nomes n WHERE n.chave = e.chave)
    UNION ALL
    SELECT format('"%s" aparece mais de uma vez (%s).', min(r.nome), string_agg(format('time %s', e.time_n), ', ' ORDER BY e.time_n))
    FROM _escalados e JOIN _ranking r ON r.id = e.id GROUP BY e.id HAVING count(*) > 1
  ) x;
  IF v_erros IS NOT NULL THEN
    RAISE EXCEPTION E'Nada foi gravado. Corrija:\n%', v_erros;
  END IF;
  IF (SELECT count(*) FROM _escalados) < 4 THEN
    RAISE EXCEPTION 'A pelada precisa de pelo menos 4 jogadores.';
  END IF;
  IF (SELECT count(*) FROM _escalados) > 120 THEN
    RAISE EXCEPTION 'O app aceita no máximo 120 jogadores por pelada.';
  END IF;

  -- Próximo número livre, contando peladas existentes e números reservados por exclusões.
  LOCK TABLE peladamas_documents IN SHARE ROW EXCLUSIVE MODE;
  SELECT coalesce(max((regexp_match(path, '^(?:peladas|excluidas)/pelada_(\d+)\.(?:csv|json)$'))[1]::int), 0) + 1 INTO v_numero
  FROM peladamas_documents WHERE path ~ '^(?:peladas|excluidas)/pelada_\d+\.(?:csv|json)$';

  v_arquivo   := format('partidas/pelada_%s_%s.json', v_numero, gen_random_uuid());
  v_criada_em := to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');

  -- Times no formato que o botão "Sortear times" grava.
  -- Referência: o 1º da lista, ou a maior nota (desempate pelo nome), conforme v_primeiro_e_referencia.
  SELECT jsonb_build_object('teams', jsonb_agg(time_obj ORDER BY time_n), 'matches', '[]'::jsonb) INTO v_json
  FROM (
    SELECT e.time_n, jsonb_build_object(
      'id', 'time-' || e.time_n,
      'name', 'Time ' || e.time_n,
      'playerIds', jsonb_agg(e.id ORDER BY e.pos),
      'leaderId', (SELECT e2.id FROM _escalados e2 JOIN _ranking r2 ON r2.id = e2.id
                   WHERE e2.time_n = e.time_n
                   ORDER BY CASE WHEN v_primeiro_e_referencia THEN e2.pos END, r2.estrelas DESC, r2.nome LIMIT 1)
    ) AS time_obj
    FROM _escalados e GROUP BY e.time_n
  ) t;

  -- CSV da pelada igual ao do app: BOM, separador ";", fim de linha CRLF.
  SELECT chr(65279)
    || 'id;nome;apelidos;estrelas;criada_em;gols;assistencias;estado_partidas;data_pelada;duracao_partida;qtd_partidas' || crlf
    || string_agg(concat_ws(';', r.id, r.nome, r.apelidos, r.estrelas_txt, v_criada_em, '0', '0', v_arquivo,
                            to_char(v_data, 'YYYY-MM-DD'), v_duracao::text, '0'), crlf ORDER BY e.time_n, e.pos)
    || crlf
  INTO v_csv
  FROM _escalados e JOIN _ranking r ON r.id = e.id;

  INSERT INTO peladamas_documents(path, content) VALUES (v_arquivo, v_json::text);
  INSERT INTO peladamas_documents(path, content) VALUES (format('peladas/pelada_%s.csv', v_numero), v_csv);

  RAISE NOTICE 'Pelada % criada com % times e % jogadores.', v_numero, jsonb_array_length(v_times), (SELECT count(*) FROM _escalados);
END $$;

-- Confere o resultado: a pelada mais recente e seus times.
SELECT p.path AS pelada,
       (SELECT string_agg(format('%s: %s jogadores', t->>'name', jsonb_array_length(t->'playerIds')), ' | ')
        FROM jsonb_array_elements(m.content::jsonb->'teams') t) AS times
FROM peladamas_documents p
JOIN peladamas_documents m ON m.path = substring(p.content FROM '(partidas/pelada_\d+_[a-f0-9-]+\.json)')
WHERE p.path ~ '^peladas/pelada_\d+\.csv$'
ORDER BY p.updated_at DESC
LIMIT 1;
